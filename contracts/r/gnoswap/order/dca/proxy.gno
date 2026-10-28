package dca

// CreateOrder creates an order that sells amountPerExecution of inputToken
// for outputToken every interval seconds, executionCount times,
// and returns its ID.
//
// The caller must first approve Address()
// for amountPerExecution*executionCount.
// The execution fee is global and admin-set (see GetConfig): the rate in
// effect applies to every round's swap output.
// Orders with the same inputToken, outputToken, interval, and slotOffset
// share one group and execute together. Each round trades on the pair's best pool,
// chosen at execution time (see GetExecutionQuote).
//
// The caller also pays the storage deposit of the order's execution logs,
// one per three rounds; each is refunded to whoever releases it after all of
// its rounds execute (see ClaimGroupOrders).
//
// Parameters:
//   - tokenIn, tokenOut: at least one direct pool must connect them.
//   - interval: one of GetConfigJSON().allowedIntervals.
//
// Reverts while the execute operation is halted for DCA
// in gno.land/r/gnoswap/order/halt.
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
// Owner only. Reverts while the withdraw operation is halted.
func CancelOrder(cur realm, orderID uint64) (int64, int64) {
	return getImplementation().CancelOrder(0, cur, orderID)
}

// Claim pays accrued output to the order owner and returns the amount.
// Anyone may call it, e.g. a keeper delivering output;
// proceeds always go to the owner.
//
// Reverts while the withdraw operation is halted.
func Claim(cur realm, orderID uint64) int64 {
	return getImplementation().Claim(0, cur, orderID)
}

// ExecuteGroup runs the next round of a group once it is due.
// Only accounts holding the DCA keeper role in gno.land/r/gnoswap/order/keeper
// may call it: the ExecuteGroup selector is assigned to DCAKeeperRole at
// deployment, and admin or governance grants the role or reassigns it.
// It returns the round input and the output credited to the orders,
// after the router fee and the execution fee.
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
// eligible when its spot tick is within maxTickDeviation of its TWAP.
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
// Finished orders are deleted, and the freed storage deposit is refunded
// to the caller.
//
// Reverts while the withdraw operation is halted.
func SettleGroup(cur realm, groupID string, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	return getImplementation().SettleGroup(0, cur, groupID, startAfterOrderID, maxOrders)
}

// SetExecutionFeeRate sets the share of each execution's output,
// in basis points (0 to 1000, the router's swap fee bound),
// sent to the protocol fee realm.
//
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
// (one minute to one year). The interval starts with a single slot,
// offset 0 (see SetSlotStep). Admin or governance only.
func AddAllowedInterval(cur realm, interval int64) {
	getImplementation().AddAllowedInterval(0, cur, interval)
}

// RemoveAllowedInterval stops new orders from using interval.
// Existing orders and groups of that interval keep running until they finish;
// its slot step is dropped, and re-adding it starts from a single slot.
// At least one interval must stay allowed. Admin or governance only.
func RemoveAllowedInterval(cur realm, interval int64) {
	getImplementation().RemoveAllowedInterval(0, cur, interval)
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

// WithdrawFee withdraws prepaid creation fees. Admin or governance only.
// Reverts while the withdraw operation is halted.
func WithdrawFee(cur realm, tokenPath string, recipient address, amount int64) {
	getImplementation().WithdrawFee(0, cur, tokenPath, recipient, amount)
}
