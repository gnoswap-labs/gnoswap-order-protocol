package impl

import (
	"errors"
	"sort"
	"strconv"

	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	bptree "gno.land/p/nt/bptree/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/pool"
)

// Pool selection.
//
// A round trades on one direct pool of the pair, chosen at execution time:
//
//  1. candidates: whitelisted pools of the pair, one per fee tier, by fee
//  2. ranking: the pool whose DrySwap of the full round amount returns the
//     most output, consuming all input; ties keep the lower fee
//
// A pool without active liquidity at its current price is ineligible without a
// DrySwap: a swap there walks the tick range up to the price limit, which can
// exhaust the gas of the round or of a quote, and with it every round of the
// pair.
//
// To save gas, a round quotes only when the pair has two or more pools.
// A single pool is used directly; the round reverts
// if that pool cannot absorb the full input.

// reasonNoActiveLiquidity is the ineligibility reason of a pool without active
// liquidity at its current price.
const reasonNoActiveLiquidity = "no active liquidity at the current price"

// poolCandidate is one pool of the pair and its evaluation for a round.
type poolCandidate struct {
	poolPath         string
	fee              uint32
	ineligibleReason string // why the pool is ineligible; "" when eligible
	isQuoted         bool
	quotedAmountOut  int64 // pool output for the full round
}

func (c *poolCandidate) isEligible() bool { return c.ineligibleReason == "" }

// getCandidatePools returns the whitelisted pools of the pair,
// ordered by fee tier.
func getCandidatePools(whitelistedPools *bptree.BPTree, inputToken string, outputToken string) []*poolCandidate {
	tickSpacings := pool.GetFeeAmountTickSpacings()

	fees := make([]int, 0, len(tickSpacings))
	for fee := range tickSpacings {
		fees = append(fees, int(fee))
	}

	sort.Ints(fees)

	candidates := []*poolCandidate{}

	for _, fee := range fees {
		poolPath := pool.GetPoolPath(inputToken, outputToken, uint32(fee))
		if whitelistedPools.Has(poolPath) && pool.ExistsPoolPath(poolPath) {
			candidates = append(candidates, &poolCandidate{poolPath: poolPath, fee: uint32(fee)})
		}
	}

	return candidates
}

// selectPool evaluates the pair's whitelisted pools for a round of amountIn
// and returns the chosen pool (nil if none can fill it) with all candidates.
// quoteAll quotes every pool, even when the pair has only one.
func selectPool(
	whitelistedPools *bptree.BPTree,
	inputToken string,
	outputToken string,
	amountIn int64,
	quoteAll bool,
) (*poolCandidate, []*poolCandidate) {
	candidates := getCandidatePools(whitelistedPools, inputToken, outputToken)
	if len(candidates) == 0 {
		return nil, candidates
	}

	if len(candidates) == 1 && !quoteAll {
		return candidates[0], candidates
	}

	var bestCandidate *poolCandidate

	for _, candidate := range candidates {
		if reason := liquidityIneligibility(candidate.poolPath); reason != "" {
			candidate.ineligibleReason = reason
			continue
		}

		quotedAmountOut, err := quoteExactIn(inputToken, outputToken, candidate.fee, amountIn)
		if err != nil {
			candidate.ineligibleReason = err.Error()
			continue
		}

		candidate.isQuoted = true
		candidate.quotedAmountOut = quotedAmountOut

		if bestCandidate == nil || quotedAmountOut > bestCandidate.quotedAmountOut {
			bestCandidate = candidate
		}
	}

	return bestCandidate, candidates
}

// quoteReferenceAmountOut quotes selling amountIn at once, now, on the pair's
// best whitelisted pool: what a one-off swap of the
// whole order would return. Order fills are measured against it. It is 0 when
// no pool can absorb the whole amount.
func quoteReferenceAmountOut(whitelistedPools *bptree.BPTree, inputToken string, outputToken string, amountIn int64) int64 {
	selectedPool, _ := selectPool(whitelistedPools, inputToken, outputToken, amountIn, true)
	if selectedPool == nil {
		return 0
	}

	return selectedPool.quotedAmountOut
}

// orderReference is the one-off swap baseline of an order, split like a
// round's result: the pool output, the execution fee on it, and the rest.
type orderReference struct {
	swapAmountOut      int64 // DrySwap output of the whole deposit, before the execution fee
	executionFeeAmount int64 // execution fee on swapAmountOut at executionFeeRate
	amountOut          int64 // swapAmountOut net of the execution fee
	executionFeeRate   int64 // basis points applied to swapAmountOut
}

// quoteOrderReference quotes selling amountIn at once, now, like a round:
// the best whitelisted pool's DrySwap output (quoteReferenceAmountOut) less
// the execution fee at executionFeeRate, so the baseline bears the same fee
// the order's fills do. Every amount is 0 when no pool can absorb amountIn.
func quoteOrderReference(
	whitelistedPools *bptree.BPTree,
	inputToken string,
	outputToken string,
	amountIn int64,
	executionFeeRate int64,
) (orderReference, error) {
	swapAmountOut := quoteReferenceAmountOut(whitelistedPools, inputToken, outputToken, amountIn)

	executionFeeAmount, err := pdca.CalculateExecutionFeeAmount(swapAmountOut, executionFeeRate)
	if err != nil {
		return orderReference{}, err
	}

	return orderReference{
		swapAmountOut:      swapAmountOut,
		executionFeeAmount: executionFeeAmount,
		amountOut:          gnsmath.SafeSubInt64(swapAmountOut, executionFeeAmount),
		executionFeeRate:   executionFeeRate,
	}, nil
}

// liquidityIneligibility returns why a pool cannot be quoted for lack of active
// liquidity at its current price; "" when it has some.
func liquidityIneligibility(poolPath string) string {
	liquidity, err := pool.GetLiquidity(poolPath)
	if err != nil {
		return err.Error()
	}

	if liquidity == "0" {
		return reasonNoActiveLiquidity
	}

	return ""
}

// selectRoundPool is selectPool for execution. When no pool can fill the
// round, it returns an error listing each candidate's reason.
// A pair without a whitelisted pool has no candidates.
func selectRoundPool(whitelistedPools *bptree.BPTree, group *pdca.Group, amountIn int64) (*poolCandidate, error) {
	selectedPool, candidates := selectPool(whitelistedPools, group.InputToken(), group.OutputToken(), amountIn, false)
	if selectedPool != nil {
		return selectedPool, nil
	}

	details := ufmt.Sprintf("groupId(%s)", group.ID())
	for _, candidate := range candidates {
		details += ufmt.Sprintf("; %s: %s", candidate.poolPath, candidate.ineligibleReason)
	}

	return nil, makeErrorWithDetails(errNoEligiblePool, details)
}

// quoteExactIn simulates selling amountIn on the pair's pool of fee tier fee
// and returns the pool output. It fails unless the whole input is consumed.
func quoteExactIn(inputToken string, outputToken string, fee uint32, amountIn int64) (int64, error) {
	zeroForOne, token0, token1, priceLimit := swapDirection(inputToken, outputToken)

	amount0, amount1, err := pool.DrySwap(token0, token1, fee, zeroForOne, strconv.FormatInt(amountIn, 10), priceLimit)
	if err != nil {
		return 0, err
	}

	consumedAmount, outputAmount := amount0, amount1
	if !zeroForOne {
		consumedAmount, outputAmount = amount1, amount0
	}

	consumedAmountIn, err := strconv.ParseInt(consumedAmount, 10, 64)
	if err != nil {
		return 0, err
	}

	if consumedAmountIn != amountIn {
		return 0, ufmt.Errorf("quote consumed %d of %d input", consumedAmountIn, amountIn)
	}

	amountOut, err := strconv.ParseInt(outputAmount, 10, 64)
	if err != nil {
		return 0, err
	}

	if amountOut >= 0 {
		return 0, errors.New("quote returned no output")
	}

	return -amountOut, nil
}
