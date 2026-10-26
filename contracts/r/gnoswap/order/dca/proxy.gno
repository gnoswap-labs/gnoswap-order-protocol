package dca

// CreateOrder creates an order that sells amountPerExecution of tokenIn
// for tokenOut every interval seconds, totalExecutions times,
// and returns its ID.
//
// The caller must first approve Address()
// for amountPerExecution*totalExecutions.
// Orders with the same tokenIn, tokenOut, and interval share one group
// and execute together. Each round trades on the pair's best pool,
// chosen at execution time (see GetExecutionQuote).
//
// Parameters:
//   - tokenIn, tokenOut: at least one direct pool must connect them.
//   - interval: one of GetConfigJSON().allowedIntervals.
func CreateOrder(
	cur realm,
	tokenIn string,
	tokenOut string,
	interval int64,
	amountPerExecution int64,
	totalExecutions int64,
) uint64 {
	return getImplementation().CreateOrder(0, cur, tokenIn, tokenOut, interval, amountPerExecution, totalExecutions)
}

// CancelOrder pays accrued output, refunds unsold input, and closes the order.
// It returns the refunded input and the output paid by this call.
//
// Owner only.
func CancelOrder(cur realm, orderID uint64) (int64, int64) {
	return getImplementation().CancelOrder(0, cur, orderID)
}

// Claim pays accrued output to the order owner and returns the amount.
// Anyone may call it, e.g. a keeper delivering output;
// proceeds always go to the owner.
func Claim(cur realm, orderID uint64) int64 {
	return getImplementation().Claim(0, cur, orderID)
}

// ExecuteGroup runs the next round of a group once it is due.
// Anyone may call it.
// It returns the round input and the output received after the router fee.
//
// Parameters:
//   - groupID: see GetExecutableGroups.
//   - amountOutMin: minimum router output; 0 disables it.
//   - expectedAmountIn: the group rate amountOutMin was quoted for.
//     If the rate changed before execution,
//     amountOutMin is scaled to keep the same minimum price.
//     0 applies amountOutMin unscaled.
//
// Pool selection: among the pair's pools (one per fee tier),
// the pool with the best quote for the full round is used.
// The round reverts when no pool can fill it.
func ExecuteGroup(cur realm, groupID string, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	return getImplementation().ExecuteGroup(0, cur, groupID, expectedAmountIn, amountOutMin)
}

// SettleGroup pays accrued output to the owners of a group's active orders,
// as Claim does, so owners receive output without claiming.
// Anyone may call it; output always goes to the order owner.
//
// One call examines at most min(maxOrders, maxSettleBatch) orders after
// startAfterOrderID, in ID order. It returns the number of orders paid or
// completed and the cursor for the next call; repeat until the cursor is 0.
//
// Finished orders are deleted, and the freed storage deposit is refunded
// to the caller.
func SettleGroup(cur realm, groupID string, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	return getImplementation().SettleGroup(0, cur, groupID, startAfterOrderID, maxOrders)
}
