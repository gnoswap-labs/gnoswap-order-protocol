package impl

import (
	"sort"
	"strconv"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/router"
)

type poolCandidate struct {
	poolPath string
	fee      uint32
	quoted   bool
	quoteOut int64
}

// candidatePools returns existing direct pools ordered by fee tier.
func candidatePools(tokenIn, tokenOut string) []*poolCandidate {
	tickSpacings := pool.GetFeeAmountTickSpacings()
	fees := make([]int, 0, len(tickSpacings))
	for fee := range tickSpacings {
		fees = append(fees, int(fee))
	}
	sort.Ints(fees)

	candidates := make([]*poolCandidate, 0, len(fees))
	for _, fee := range fees {
		poolPath := pool.GetPoolPath(tokenIn, tokenOut, uint32(fee))
		if pool.ExistsPoolPath(poolPath) {
			candidates = append(candidates, &poolCandidate{poolPath: poolPath, fee: uint32(fee)})
		}
	}
	return candidates
}

// selectOrderPool quotes every existing pool for this fill and returns the
// one with the highest Router-net output, breaking ties by lower fee.
func selectOrderPool(order *plimit.Order, amountIn int64) (*poolCandidate, error) {
	candidates := candidatePools(order.TokenIn(), order.TokenOut())
	for _, candidate := range candidates {
		input, output, err := router.DrySwapRoute(
			order.TokenIn(), order.TokenOut(), strconv.FormatInt(amountIn, 10),
			"EXACT_IN", buildOrderRoutePath(order, candidate.fee), "100", "0",
		)
		if err != nil {
			continue
		}
		if !recordPoolQuote(candidate, amountIn, input, output) {
			continue
		}
	}

	selected := bestQuotedPool(candidates)
	if selected == nil {
		return nil, makeErrorWithDetails(errNoExecutablePool, order.TokenIn()+":"+order.TokenOut())
	}
	return selected, nil
}

// recordPoolQuote accepts only a full-input quote with positive output.
func recordPoolQuote(candidate *poolCandidate, amountIn int64, input, output string) bool {
	consumed, err := parseRouterAmount(input)
	if err != nil || consumed != amountIn {
		return false
	}
	quoteOut, err := parseRouterAmount(output)
	if err != nil || quoteOut <= 0 {
		return false
	}
	candidate.quoted = true
	candidate.quoteOut = quoteOut
	return true
}

// bestQuotedPool ignores unusable quotes and applies output/fee ranking.
func bestQuotedPool(candidates []*poolCandidate) *poolCandidate {
	var best *poolCandidate
	for _, candidate := range candidates {
		if !candidate.quoted || candidate.quoteOut <= 0 {
			continue
		}
		if best == nil || candidate.quoteOut > best.quoteOut ||
			(candidate.quoteOut == best.quoteOut && candidate.fee < best.fee) {
			best = candidate
		}
	}
	return best
}

func buildOrderRoutePath(order *plimit.Order, fee uint32) string {
	return order.TokenIn() + ":" + order.TokenOut() + ":" + strconv.FormatUint(uint64(fee), 10)
}
