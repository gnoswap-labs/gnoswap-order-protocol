package limit

// CreateOrder escrows makingAmount of tokenIn for takingAmount of tokenOut.
// Each fill supplies its own routing plan.
// slippageBps=0 enforces the making/taking ratio or better.
// expiresAt must be positive and within the configured duration bounds.
// The execution fee rate is snapshotted into each new order.
// The caller must first approve Address() for makingAmount.
// Reverts while execution is halted for Limit orders.
func CreateOrder(
	cur realm,
	tokenIn string,
	tokenOut string,
	makingAmount int64,
	takingAmount int64,
	slippageBps int64,
	expiresAt int64,
) uint64 {
	return getImplementation().CreateOrder(0, cur, tokenIn, tokenOut, makingAmount, takingAmount, slippageBps, expiresAt)
}

// CancelOrder refunds the remaining input and removes the order from the indexes.
// A past-deadline refund uses the expired event.
// It returns the refunded input.
//
// Owner only. Reverts while withdrawals are halted for limit orders.
func CancelOrder(cur realm, orderID uint64) int64 {
	return getImplementation().CancelOrder(0, cur, orderID)
}

// ExecuteOrder partially or fully fills a pending, unexpired order with exactly amountIn.
// The immediate caller must be authorized by the shared keeper policy.
// Output is paid to the owner immediately, net of the order's execution fee.
// It returns the input consumed and the Router-net output.
// Reverts while execution is halted for limit orders.
// routeArr and quoteArr are passed to the Router unchanged, supporting
// multi-hop paths and input splits. No route is selected, stored, or substituted.
func ExecuteOrder(cur realm, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	return getImplementation().ExecuteOrder(0, cur, orderID, amountIn, routeArr, quoteArr)
}

// ExecuteOrderSingle fills up to maxAmountIn through one pool in route.
// A nonzero sqrtPriceLimitX96 stops at that pool price and may leave input
// unspent in escrow. Zero requires the Router to consume maxAmountIn in full.
// The order's minimum owner-net output is enforced on the actual input.
// Returns actual input and Router-net output before the order's execution fee;
// the owner is paid immediately after that fee is deducted.
// The immediate caller must be authorized for ExecuteOrderSingle by the shared
// keeper policy. Reverts while execution is halted for limit orders.
func ExecuteOrderSingle(cur realm, orderID uint64, maxAmountIn int64, route, sqrtPriceLimitX96 string) (int64, int64) {
	return getImplementation().ExecuteOrderSingle(0, cur, orderID, maxAmountIn, route, sqrtPriceLimitX96)
}

// CleanupExpiredOrders refunds pending orders after their deadline.
// Anyone may call it.
//
// One call examines at most min(maxOrders, maxCleanupBatchSize) orders after
// startAfterOrderID, in ID order. It returns the number of orders expired and
// the cursor for the next call; repeat until the cursor is 0.
// Reverts while withdrawals are halted for limit orders.
func CleanupExpiredOrders(cur realm, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	return getImplementation().CleanupExpiredOrders(0, cur, startAfterOrderID, maxOrders)
}

// SetExecutionFeeRate sets the execution fee rate snapshotted into new orders,
// in basis points of gross output.
// Admin or governance only.
func SetExecutionFeeRate(cur realm, executionFeeRate int64) {
	getImplementation().SetExecutionFeeRate(0, cur, executionFeeRate)
}

// SetMinMakingAmount sets the minimum input amount for new orders, in raw token units.
// Existing orders are unaffected. Admin or governance only.
func SetMinMakingAmount(cur realm, minMakingAmount int64) {
	getImplementation().SetMinMakingAmount(0, cur, minMakingAmount)
}

// SetOrderDeadlines sets the allowed order duration range for new orders,
// in seconds. Admin or governance only.
func SetOrderDeadlines(cur realm, minDuration int64, maxDuration int64) {
	getImplementation().SetOrderDeadlines(0, cur, minDuration, maxDuration)
}

// SetMaxCleanupBatchSize caps the orders one CleanupExpiredOrders call examines,
// bounding its gas. Admin or governance only.
func SetMaxCleanupBatchSize(cur realm, maxCleanupBatchSize int64) {
	getImplementation().SetMaxCleanupBatchSize(0, cur, maxCleanupBatchSize)
}

// SetMaxSlippageBps sets the slippage cap for new orders in [0, 10000] bps.
// Existing orders keep their slippage. Admin or governance only.
func SetMaxSlippageBps(cur realm, maxSlippageBps int64) {
	getImplementation().SetMaxSlippageBps(0, cur, maxSlippageBps)
}
