package dca

// CreateOrder creates an order that sells amountPerExecution of inputToken
// for outputToken every interval seconds, executionCount times,
// and returns its ID.
//
// The caller must first approve Address()
// for amountPerExecution*totalExecutions plus the creation fee.
// Fees are global and admin-set (see GetConfigJSON): the creation fee is
// prepaid here, and the execution fee in effect applies to every round.
// Orders with the same tokenIn, tokenOut, and interval share one group
// and execute together. Each round trades on the pair's best eligible pool,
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
// The prepaid creation fee is not refunded.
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
// after the router fee and the protocol fee.
// The caller receives executionFeeRate of the round input, in inputToken;
// only the rest is swapped. See GetExecutionQuote for both fees.
//
// Parameters:
//   - groupID: see GetExecutableGroups.
//   - amountOutMin: minimum router output, before the execution fee;
//     0 disables it.
//   - expectedAmountIn: the group orderAmount amountOutMin was quoted for.
//     The round reverts if the orderAmount differs;
//     0 is accepted only with amountOutMin 0.
//
// Pool selection: among the pair's pools (one per fee tier), a pool is
// eligible when its spot tick is within maxTwapTickDeviation of its TWAP.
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

// SetMaxSettleBatch caps the orders one SettleGroup call examines,
// bounding its gas. Admin or governance only.
func SetMaxSettleBatch(cur realm, maxSettleBatch int64) {
	getImplementation().SetMaxSettleBatch(0, cur, maxSettleBatch)
}

// WithdrawCreationFee transfers prepaid creation fees of tokenPath to
// recipient (see GetPendingCreationFeeAmount). Protocol fees are not
// withdrawn here: they are forwarded to the protocol fee realm.
// Admin or governance only.
func WithdrawCreationFee(cur realm, tokenPath string, recipient address, amount int64) {
	getImplementation().WithdrawCreationFee(0, cur, tokenPath, recipient, amount)
}
