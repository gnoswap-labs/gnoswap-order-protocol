package dca

// CreateOrder creates an order that sells amountPerExecution of inputToken
// for outputToken every interval seconds, executionCount times,
// and returns its ID.
//
// The caller must first approve Address()
// for amountPerExecution*executionCount.
// Orders with the same inputToken, outputToken, and interval share one group
// and execute together. Each round trades on the pair's best pool,
// chosen at execution time (see GetExecutionQuote).
//
// The caller also pays the storage deposit of the execution logs of rounds
// no order covered yet; it is refunded to whoever releases them after the
// rounds execute (see ClaimGroupOrders).
//
// Parameters:
//   - inputToken, outputToken: at least one direct pool must connect them.
//   - interval: one of GetConfig().AllowedIntervals().
func CreateOrder(
	cur realm,
	inputToken string,
	outputToken string,
	interval int64,
	amountPerExecution int64,
	executionCount int64,
) uint64 {
	return getImplementation().CreateOrder(0, cur, inputToken, outputToken, interval, amountPerExecution, executionCount)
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
// The group's executed logs are released,
// and their storage deposit is refunded to the caller.
func Claim(cur realm, orderID uint64) int64 {
	return getImplementation().Claim(0, cur, orderID)
}

// ExecuteGroup runs the next round of a group once it is due.
// Anyone may call it.
// It returns the round input and the output credited to the orders,
// after the router fee and the protocol fee.
//
// Parameters:
//   - groupID: see GetExecutableGroups.
//   - amountOutMin: minimum router output, before the protocol fee;
//     0 disables it.
//   - expectedAmountIn: the group orderAmount amountOutMin was quoted for.
//     If the orderAmount changed before execution,
//     amountOutMin is scaled to keep the same minimum price.
//     0 applies amountOutMin unscaled.
//
// Pool selection: among the pair's pools (one per fee tier),
// the pool with the best quote for the full round is used.
// The round reverts when no pool can fill it.
func ExecuteGroup(cur realm, groupID string, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	return getImplementation().ExecuteGroup(0, cur, groupID, expectedAmountIn, amountOutMin)
}

// ClaimGroupOrders pays accrued output to the owners of a group's active
// orders, as Claim does, so owners receive output without claiming.
// Anyone may call it; output always goes to the order owner.
//
// One call examines at most min(maxOrderCount, maxClaimBatchSize) orders
// after startAfterOrderID, in ID order. It returns the number of orders paid
// or completed and the cursor for the next call; repeat until the cursor is 0.
//
// The group's executed logs are released and finished orders are deleted;
// the freed storage deposit is refunded to the caller.
func ClaimGroupOrders(cur realm, groupID string, startAfterOrderID uint64, maxOrderCount int) (int, uint64) {
	return getImplementation().ClaimGroupOrders(0, cur, groupID, startAfterOrderID, maxOrderCount)
}

// SetProtocolFeeRate sets the share of each execution's output,
// in basis points (0 to 10000), sent to the protocol fee realm.
//
// Admin or governance only.
func SetProtocolFeeRate(cur realm, protocolFeeRate int64) {
	getImplementation().SetProtocolFeeRate(0, cur, protocolFeeRate)
}
