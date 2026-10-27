package limit

// CreateOrder escrows amountIn of tokenIn for a direct-pool swap to tokenOut,
// and returns its ID. The best executable pool is selected at execution time.
//
// The caller must first approve Address() for amountIn.
// The execution fee rate is snapshotted into the order; fee transfers use the
// currently configured recipient (see GetConfig).
//
// Parameters:
//   - tokenIn: registered input token.
//   - tokenOut: distinct registered output token with an existing direct pool.
//   - minAmountOut: owner-net output for the full amountIn.
//   - slippageBps: tolerance below minAmountOut (max 1000).
//   - expiredAt: unix seconds, within the configured order deadlines.
//
// Reverts while withdrawals are halted for limit orders.
func CreateOrder(
	cur realm,
	tokenIn string,
	tokenOut string,
	amountIn int64,
	minAmountOut int64,
	slippageBps int64,
	expiredAt int64,
) uint64 {
	return getImplementation().CreateOrder(0, cur, tokenIn, tokenOut, amountIn, minAmountOut, slippageBps, expiredAt)
}

// CancelOrder refunds the remaining input and closes the order.
// A past-expiry order is closed as expired and still refunds.
// It returns the refunded input.
//
// Owner only. Reverts while withdrawals are halted for limit orders.
func CancelOrder(cur realm, orderID uint64) int64 {
	return getImplementation().CancelOrder(0, cur, orderID)
}

// ExecuteOrder partially or fully fills an active order with exactly amountIn.
// The immediate caller must be authorized by the shared keeper policy.
// Output is paid to the owner immediately, net of the order's execution fee.
// It returns the input consumed and the Router-net output.
// Reverts while execution or withdrawals are halted for limit orders.
// routeArr and quoteArr are passed to the Router unchanged, supporting
// multi-hop paths and input splits. No route is selected, stored, or substituted.
func ExecuteOrder(cur realm, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	return getImplementation().ExecuteOrder(0, cur, orderID, amountIn, routeArr, quoteArr)
}

// CleanupExpiredOrders expires active orders past their deadline
// and refunds their remaining input to the owners.
// Anyone may call it.
//
// One call examines at most min(maxOrders, maxCleanupBatch) orders after
// startAfterOrderID, in ID order. It returns the number of orders expired and
// the cursor for the next call; repeat until the cursor is 0.
// Reverts while withdrawals are halted for limit orders.
func CleanupExpiredOrders(cur realm, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	return getImplementation().CleanupExpiredOrders(0, cur, startAfterOrderID, maxOrders)
}

// SetExecutionFeeBps sets the execution fee snapshotted into new orders,
// in bps of the gross output (max 50). Admin or governance only.
func SetExecutionFeeBps(cur realm, feeBps int64) {
	getImplementation().SetExecutionFeeBps(0, cur, feeBps)
}

// SetOrderDeadlines sets the allowed order duration range for new orders,
// in seconds. Admin or governance only.
func SetOrderDeadlines(cur realm, minDuration int64, maxDuration int64) {
	getImplementation().SetOrderDeadlines(0, cur, minDuration, maxDuration)
}

// SetMaxCleanupBatch caps the orders one CleanupExpiredOrders call examines,
// bounding its gas. Admin or governance only.
func SetMaxCleanupBatch(cur realm, maxOrders int64) {
	getImplementation().SetMaxCleanupBatch(0, cur, maxOrders)
}

// SetFeeRecipient changes the global recipient used for fee transfers
// immediately.
// Admin or governance only.
func SetFeeRecipient(cur realm, recipient address) {
	getImplementation().SetFeeRecipient(0, cur, recipient)
}
