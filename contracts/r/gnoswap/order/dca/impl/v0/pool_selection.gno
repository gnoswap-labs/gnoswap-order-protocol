package impl

import (
	"errors"
	"sort"
	"strconv"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/pool"
)

// Pool selection.
//
// A round trades on one direct pool of the pair, chosen at execution time:
//
//  1. candidates: existing pools of the pair, one per fee tier, by fee
//  2. ranking: the pool whose DrySwap of the full round amount returns the
//     most output, consuming all input; ties keep the lower fee
//
// To save gas, a round quotes only when the pair has two or more pools.
// A single pool is used directly; the router reverts the swap
// if that pool cannot absorb the full input.

// Sqrt price limits that never bind, as used by the router.
const (
	minSqrtRatioPlusOne  = "4295128740"
	maxSqrtRatioMinusOne = "1461446703485210103287273052203988822378723970341"
)

// poolCandidate is one pool of the pair and its evaluation for a round.
type poolCandidate struct {
	poolPath string
	fee      uint32
	reason   string // why the pool is ineligible; "" when eligible
	quoted   bool
	quoteOut int64 // pool output for the full round, before the router fee
}

func (c *poolCandidate) eligible() bool { return c.reason == "" }

// candidatePools returns the existing pools of the pair, ordered by fee tier.
func candidatePools(tokenIn string, tokenOut string) []*poolCandidate {
	tickSpacings := pool.GetFeeAmountTickSpacings()

	fees := make([]int, 0, len(tickSpacings))
	for fee := range tickSpacings {
		fees = append(fees, int(fee))
	}

	sort.Ints(fees)

	candidates := []*poolCandidate{}
	for _, fee := range fees {
		poolPath := pool.GetPoolPath(tokenIn, tokenOut, uint32(fee))
		if pool.ExistsPoolPath(poolPath) {
			candidates = append(candidates, &poolCandidate{poolPath: poolPath, fee: uint32(fee)})
		}
	}

	return candidates
}

// selectPool evaluates the pair's pools for a round of amountIn
// and returns the chosen pool (nil if none can fill it) with all candidates.
// quoteAll quotes every pool, even when the pair has only one.
func selectPool(tokenIn string, tokenOut string, amountIn int64, quoteAll bool) (*poolCandidate, []*poolCandidate) {
	candidates := candidatePools(tokenIn, tokenOut)
	if len(candidates) == 0 {
		return nil, candidates
	}

	if len(candidates) == 1 && !quoteAll {
		return candidates[0], candidates
	}

	var best *poolCandidate
	for _, c := range candidates {
		out, err := quoteExactIn(tokenIn, tokenOut, c.fee, amountIn)
		if err != nil {
			c.reason = err.Error()
			continue
		}

		c.quoted = true
		c.quoteOut = out

		if best == nil || out > best.quoteOut {
			best = c
		}
	}

	return best, candidates
}

// selectRoundPool is selectPool for execution. When no pool can fill the
// round, it returns an error listing each candidate's reason.
func selectRoundPool(group *pdca.Group, amountIn int64) (*poolCandidate, error) {
	selected, candidates := selectPool(group.TokenIn(), group.TokenOut(), amountIn, false)
	if selected != nil {
		return selected, nil
	}

	details := ufmt.Sprintf("groupId(%s)", group.ID())
	for _, c := range candidates {
		details += ufmt.Sprintf("; %s: %s", c.poolPath, c.reason)
	}

	return nil, makeErrorWithDetails(errNoEligiblePool, details)
}

// quoteExactIn simulates selling amountIn on the pair's pool of fee tier fee
// and returns the pool output. It fails unless the whole input is consumed.
func quoteExactIn(tokenIn string, tokenOut string, fee uint32, amountIn int64) (int64, error) {
	zeroForOne := tokenIn < tokenOut
	token0, token1 := tokenIn, tokenOut
	priceLimit := minSqrtRatioPlusOne
	if !zeroForOne {
		token0, token1 = tokenOut, tokenIn
		priceLimit = maxSqrtRatioMinusOne
	}

	amount0, amount1, err := pool.DrySwap(token0, token1, fee, zeroForOne, strconv.FormatInt(amountIn, 10), priceLimit)
	if err != nil {
		return 0, err
	}

	consumed, out := amount0, amount1
	if !zeroForOne {
		consumed, out = amount1, amount0
	}

	consumedIn, err := strconv.ParseInt(consumed, 10, 64)
	if err != nil {
		return 0, err
	}
	if consumedIn != amountIn {
		return 0, ufmt.Errorf("quote consumed %d of %d input", consumedIn, amountIn)
	}

	amountOut, err := strconv.ParseInt(out, 10, 64)
	if err != nil {
		return 0, err
	}
	if amountOut >= 0 {
		return 0, errors.New("quote returned no output")
	}

	return -amountOut, nil
}
