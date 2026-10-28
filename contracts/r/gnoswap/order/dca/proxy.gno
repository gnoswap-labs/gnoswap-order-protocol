package dca

// CreateOrder creates an order that sells amountPerExecution of inputToken
// for outputToken every interval seconds, executionCount times,
// and returns its ID.
//
// The caller must first approve Address()
// for amountPerExecution*executionCount.
// Orders with the same inputToken, outputToken, interval, and slotOffset
// share one group and execute together. Each round trades on the pair's best pool,
// chosen at execution time (see GetExecutionQuote).
//
// The caller also pays the storage deposit of the order's execution logs,
// one per three rounds; each is refunded to whoever releases it after all of
// its rounds execute (see ClaimGroupOrders).
//
// Parameters:
//   - inputToken, outputToken: at least one direct pool must connect them.
//   - interval: one of GetConfig().AllowedIntervals().
//   - slotOffset: seconds after each interval boundary of the unix epoch at
//     which rounds run, a multiple of GetConfig().SlotStep(interval)
//     in [0, interval). Boundaries are UTC midnights for daily intervals;
//     weekly boundaries fall on Thursdays 00:00 UTC (1970-01-01 was one),
//     so a Monday slot is 4 days.
//     The first round waits for the next slot, or runs now if it is due.
func CreateOrder(
	cur realm,
	inputToken string,
	outputToken string,
	interval int64,
	slotOffset int64,
	amountPerExecution int64,
	executionCount int64,
) uint64 {
	return getImplementation().CreateOrder(0, cur, inputToken, outputToken, interval, slotOffset, amountPerExecution, executionCount)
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
// The order's execution logs whose rounds all executed are released,
// and their storage deposit is refunded to the caller.
func Claim(cur realm, orderID uint64) int64 {
	return getImplementation().Claim(0, cur, orderID)
}

// ExecuteGroup runs the next round of a group once it is due.
// Anyone may call it.
// It returns the round input and the output credited to the orders,
// after the router fee and the execution fee.
//
// Parameters:
//   - groupID: see GetExecutableGroups.
//   - amountOutMin: minimum router output, before the execution fee;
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
// Each order's execution logs whose rounds all executed are released and finished
// orders are deleted; the freed storage deposit is refunded to the caller,
// so the reward grows with the orders and rounds claimed.
func ClaimGroupOrders(cur realm, groupID string, startAfterOrderID uint64, maxOrderCount int) (int, uint64) {
	return getImplementation().ClaimGroupOrders(0, cur, groupID, startAfterOrderID, maxOrderCount)
}

// SetExecutionFeeRate sets the share of each execution's output,
// in basis points (0 to 1000, the router's swap fee bound),
// sent to the protocol fee realm.
//
// Admin or governance only.
func SetExecutionFeeRate(cur realm, executionFeeRate int64) {
	getImplementation().SetExecutionFeeRate(0, cur, executionFeeRate)
}

// SetSlotStep sets the spacing, in seconds, of the slot offsets new orders
// may use at interval: slotStep must divide the interval, and the interval
// then has interval/slotStep slots. slotStep == interval allows offset 0 only.
//
// Existing groups keep their slot, even one the new step no longer allows;
// only new orders are checked. Finer steps split each pair's orders into
// more groups, so each round sells less in more swaps.
//
// Admin or governance only.
func SetSlotStep(cur realm, interval int64, slotStep int64) {
	getImplementation().SetSlotStep(0, cur, interval, slotStep)
}
