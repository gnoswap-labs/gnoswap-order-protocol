package impl

import (
	"strconv"
	"strings"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/router"
)

// Creation requires a direct pool, but never chooses a route for later fills.
func hasDirectPool(tokenIn, tokenOut string) bool {
	for fee := range pool.GetFeeAmountTickSpacings() {
		if pool.ExistsPoolPath(pool.GetPoolPath(tokenIn, tokenOut, fee)) {
			return true
		}
	}
	return false
}

// validateRoute accepts one directional tokenIn:tokenOut:fee route only.
// poolPath is canonical for queries/events; the Router receives routePath unchanged.
func validateRoute(order *plimit.Order, routePath string) (string, error) {
	first := strings.Index(routePath, ":")
	if first < 1 || routePath[:first] != order.TokenIn() {
		return "", makeErrorWithDetails(errInvalidRoute, "route must start with tokenIn")
	}
	second := strings.Index(routePath[first+1:], ":")
	if second < 1 {
		return "", makeErrorWithDetails(errInvalidRoute, "expected tokenIn:tokenOut:fee")
	}
	second += first + 1
	if routePath[first+1:second] != order.TokenOut() {
		return "", makeErrorWithDetails(errInvalidRoute, "route must end with tokenOut")
	}
	fee, err := strconv.ParseUint(routePath[second+1:], 10, 32)
	if err != nil {
		return "", makeErrorWithDetails(errInvalidRoute, "expected a single direct-pool fee")
	}
	poolPath := pool.GetPoolPath(order.TokenIn(), order.TokenOut(), uint32(fee))
	if !pool.ExistsPoolPath(poolPath) {
		return "", makeErrorWithDetails(errInvalidRoute, "pool does not exist")
	}
	return poolPath, nil
}

// quoteSuppliedRoute validates and simulates only the caller's route.
// An unusable route never triggers discovery or a fallback to another pool.
func quoteSuppliedRoute(order *plimit.Order, amountIn int64, routePath string) (string, int64, error) {
	poolPath, err := validateRoute(order, routePath)
	if err != nil {
		return "", 0, err
	}
	input, output, err := router.DrySwapRoute(
		order.TokenIn(), order.TokenOut(), strconv.FormatInt(amountIn, 10),
		"EXACT_IN", routePath, "100", "0",
	)
	if err != nil {
		return poolPath, 0, makeErrorWithDetails(errNoExecutablePool, err.Error())
	}
	consumed, err := parseRouterAmount(input)
	if err != nil || consumed != amountIn {
		return poolPath, 0, makeErrorWithDetails(errNoExecutablePool, "route must consume the full input")
	}
	quoteOut, err := parseRouterAmount(output)
	if err != nil || quoteOut <= 0 {
		return poolPath, 0, makeErrorWithDetails(errNoExecutablePool, "route must return positive output")
	}
	return poolPath, quoteOut, nil
}
