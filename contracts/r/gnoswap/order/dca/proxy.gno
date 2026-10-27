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
//
// Reverts while withdrawals are halted for DCA
// in gno.land/r/gnoswap/order/halt.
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
// Owner only. Reverts while the withdraw operation is halted.
func CancelOrder(cur realm, orderID uint64) (int64, int64) {
	return getImplementation().CancelOrder(0, cur, orderID)
}

// Claim pays accrued output to the order owner and returns the amount.
// Anyone may call it, e.g. a keeper delivering output;
// proceeds always go to the owner.
// The group's executed logs are released,
// and their storage deposit is refunded to the caller.
//
// Reverts while the withdraw operation is halted.
func Claim(cur realm, orderID uint64) int64 {
	return getImplementation().Claim(0, cur, orderID)
}

// ExecuteGroup runs the next round of a group once it is due.
// Anyone may call it, unless admin or governance restricts the
// ExecuteGroup selector to a keeper role in gno.land/r/gnoswap/order/keeper.
// It returns the round input and the output credited to the orders,
// after the router fee and the protocol fee.
// The caller receives executionFeeRate of the round input, in inputToken;
// only the rest is swapped. See GetExecutionQuote for both fees.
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
// eligible when its spot tick is within maxTwapTickDeviation of its TWAP.
// The eligible pool with the best quote for the full round is used.
// The round reverts when no pool is eligible.
//
// Reverts while the execute or withdraw operation is halted.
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
//
// Reverts while the withdraw operation is halted.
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

// SetCreationFeeRate sets the creation fee prepaid by later orders,
// in basis points of an order's total input (0 to 1000).
// Admin or governance only.
func SetCreationFeeRate(cur realm, creationFeeRate int64) {
	getImplementation().SetCreationFeeRate(0, cur, creationFeeRate)
}

// SetExecutionFeeRate sets the fee paid to the executor of each execution,
// in basis points of the execution input (0 to 50).
// Admin or governance only.
func SetExecutionFeeRate(cur realm, executionFeeRate int64) {
	getImplementation().SetExecutionFeeRate(0, cur, executionFeeRate)
}

// SetOrderLimits sets the minimum input per execution
// and the maximum executions per order. Admin or governance only.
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
// over twapWindowSeconds by more than maxTwapTickDeviation ticks.
// twapWindowSeconds 0 disables the guard. Admin or governance only.
//
// The guard fails closed: without enough oracle history, rounds revert.
// Raise the pool's observation cardinality so it covers twapWindowSeconds
// (pool.IncreaseObservationCardinalityNext).
func SetPriceGuard(cur realm, twapWindowSeconds int64, maxTwapTickDeviation int64) {
	getImplementation().SetPriceGuard(0, cur, twapWindowSeconds, maxTwapTickDeviation)
}

// SetMinExecutionGapRate sets the minimum gap between two executions of a
// group, in basis points of its interval (0 to 10000), so a late execution is
// not followed right away by the next one. Admin or governance only.
func SetMinExecutionGapRate(cur realm, minExecutionGapRate int64) {
	getImplementation().SetMinExecutionGapRate(0, cur, minExecutionGapRate)
}

// SetMaxClaimBatchSize caps the orders one ClaimGroupOrders call examines,
// bounding its gas. Admin or governance only.
func SetMaxClaimBatchSize(cur realm, maxClaimBatchSize int64) {
	getImplementation().SetMaxClaimBatchSize(0, cur, maxClaimBatchSize)
}

// WithdrawCreationFee transfers prepaid creation fees of tokenPath to
// recipient (see GetPendingCreationFeeAmount). Protocol fees are not
// withdrawn here: they are forwarded to the protocol fee realm.
// Admin or governance only. Reverts while the withdraw operation is halted.
func WithdrawCreationFee(cur realm, tokenPath string, recipient address, amount int64) {
	getImplementation().WithdrawCreationFee(0, cur, tokenPath, recipient, amount)
}
