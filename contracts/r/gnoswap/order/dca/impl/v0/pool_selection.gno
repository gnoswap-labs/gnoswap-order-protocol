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
//  2. eligibility: the pool's spot tick is within maxTickDeviation of its
//     TWAP (skipped when the price guard is off)
//  3. ranking: the eligible pool whose DrySwap of the full round amount
//     returns the most output, consuming all input; ties keep the lower fee
//
// To save gas, a round quotes only when two or more pools are eligible.
// A single eligible pool is used directly; the router reverts the swap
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
// and returns the chosen pool (nil if none is eligible) with all candidates.
// quoteAll quotes every eligible pool, even when only one is eligible.
func selectPool(config *pdca.Config, tokenIn string, tokenOut string, amountIn int64, quoteAll bool) (*poolCandidate, []*poolCandidate) {
	candidates := candidatePools(tokenIn, tokenOut)

	eligible := []*poolCandidate{}
	for _, c := range candidates {
		if err := checkPriceWithinTwap(config, c.poolPath); err != nil {
			c.reason = err.Error()
			continue
		}
		eligible = append(eligible, c)
	}

	if len(eligible) == 0 {
		return nil, candidates
	}

	if len(eligible) == 1 && !quoteAll {
		return eligible[0], candidates
	}

	var best *poolCandidate
	for _, c := range eligible {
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

// selectRoundPool is selectPool for execution. When no pool is eligible,
// it returns an error listing each candidate's reason.
func selectRoundPool(config *pdca.Config, group *pdca.Group, amountIn int64) (*poolCandidate, error) {
	selected, candidates := selectPool(config, group.TokenIn(), group.TokenOut(), amountIn, false)
	if selected != nil {
		return selected, nil
	}

	details := ufmt.Sprintf("groupId(%s)", group.ID())
	for _, c := range candidates {
		details += ufmt.Sprintf("; %s: %s", c.poolPath, c.reason)
	}

	return nil, makeErrorWithDetails(errNoEligiblePool, details)
}

// checkPriceWithinTwap returns an error when the pool's spot tick is more
// than maxTickDeviation away from its TWAP tick.
//
// Oracle observations store the pre-swap tick at the block time,
// so a price moved within the current block barely moves the TWAP,
// while the spot tick shows the full move.
// Missing oracle history is an error too (fail closed):
// skipping the check there would reopen the manipulation it prevents.
func checkPriceWithinTwap(config *pdca.Config, poolPath string) error {
	window := config.TwapWindow()
	if window == 0 {
		return nil
	}

	twapTick, _, err := pool.OracleConsult(poolPath, uint32(window))
	if err != nil {
		return makeErrorWithDetails(errOracleUnavailable, ufmt.Sprintf("window(%d): %s", window, err.Error()))
	}

	spotTick, err := pool.GetSlot0Tick(poolPath)
	if err != nil {
		return makeErrorWithDetails(errInvalidPool, err.Error())
	}

	if deviation := pdca.TickDeviation(spotTick, twapTick); deviation > config.MaxTickDeviation() {
		return makeErrorWithDetails(
			errPriceDeviation,
			ufmt.Sprintf("spot tick(%d) twap tick(%d) deviation(%d) > max(%d)", spotTick, twapTick, deviation, config.MaxTickDeviation()),
		)
	}

	return nil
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
