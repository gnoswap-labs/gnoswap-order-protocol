package dca

// CreateOrder creates an order that sells amountPerExecution of inputToken
// for outputToken every interval seconds, executionCount times,
// and returns its ID.
//
// The caller must first approve Address()
// for amountPerExecution*executionCount plus the creation fee.
// Fees are global and admin-set (see GetConfig): the creation fee is
// prepaid here, and the execution fee in effect applies to every round.
// Orders with the same inputToken, outputToken, and interval share one group
// and execute together. Each round trades on the pair's best eligible pool,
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
// The prepaid creation fee is not refunded.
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
// The caller receives executionFeeBps of the round input, in inputToken.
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
// Pool selection: among the pair's pools (one per fee tier), a pool is
// eligible when its spot tick is within maxTickDeviation of its TWAP.
// The eligible pool with the best quote for the full round is used.
// The round reverts when no pool is eligible.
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

// SetCreationFeeBps sets the prepaid creation fee. Admin or governance only.
func SetCreationFeeBps(cur realm, feeBps int64) {
	getImplementation().SetCreationFeeBps(0, cur, feeBps)
}

// SetExecutionFeeBps sets the fee paid to the executor of each round,
// in bps of the round input (max 50). Admin or governance only.
func SetExecutionFeeBps(cur realm, feeBps int64) {
	getImplementation().SetExecutionFeeBps(0, cur, feeBps)
}

// SetOrderLimits sets the minimum input per round
// and the maximum rounds per order. Admin or governance only.
func SetOrderLimits(cur realm, minAmountPerExecution int64, maxExecutionCount int64) {
	getImplementation().SetOrderLimits(0, cur, minAmountPerExecution, maxExecutionCount)
}

// AddAllowedInterval allows new orders to use interval, in seconds
// (one minute to one year). Admin or governance only.
func AddAllowedInterval(cur realm, interval int64) {
	getImplementation().AddAllowedInterval(0, cur, interval)
}

// RemoveAllowedInterval stops new orders from using interval.
// Existing orders and groups of that interval keep running until they finish.
// At least one interval must stay allowed. Admin or governance only.
func RemoveAllowedInterval(cur realm, interval int64) {
	getImplementation().RemoveAllowedInterval(0, cur, interval)
}

// SetPriceGuard configures the TWAP price guard of ExecuteGroup.
// A round reverts when the pool's spot tick differs from its TWAP
// over twapWindow seconds by more than maxTickDeviation.
// twapWindow 0 disables the guard. Admin or governance only.
//
// The guard fails closed: without enough oracle history, rounds revert.
// Raise the pool's observation cardinality so it covers twapWindow
// (pool.IncreaseObservationCardinalityNext).
func SetPriceGuard(cur realm, twapWindow int64, maxTickDeviation int64) {
	getImplementation().SetPriceGuard(0, cur, twapWindow, maxTickDeviation)
}

// SetExecutionGap sets the minimum gap between two rounds of a group,
// in bps of its interval, so a late round is not followed right away
// by the next one. Admin or governance only.
func SetExecutionGap(cur realm, minExecutionGapBps int64) {
	getImplementation().SetExecutionGap(0, cur, minExecutionGapBps)
}

// SetMaxClaimBatchSize caps the orders one ClaimGroupOrders call examines,
// bounding its gas. Admin or governance only.
func SetMaxClaimBatchSize(cur realm, maxClaimBatchSize int64) {
	getImplementation().SetMaxClaimBatchSize(0, cur, maxClaimBatchSize)
}

// WithdrawFee withdraws prepaid creation fees. Admin or governance only.
func WithdrawFee(cur realm, tokenPath string, recipient address, amount int64) {
	getImplementation().WithdrawFee(0, cur, tokenPath, recipient, amount)
}
