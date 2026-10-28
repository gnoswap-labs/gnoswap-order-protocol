package limit

// CreateOrder escrows makingAmount of tokenIn for takingAmount of tokenOut.
// Each fill supplies its own routing plan.
// slippageBps=0 enforces the making/taking ratio or better; expiresAt=0 means no expiry.
// The protocol fee rate is snapshotted into each new order.
// The caller must first approve Address() for makingAmount.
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
// Owner only.
func CancelOrder(cur realm, orderID uint64) int64 {
	return getImplementation().CancelOrder(0, cur, orderID)
}

// ExecuteOrder partially or fully fills a pending, unexpired order with exactly amountIn.
// Anyone may call it; output is paid to the owner immediately,
// net of the order's protocol fee.
// It returns the input consumed and the Router-net output.
// routeArr and quoteArr are passed to the Router unchanged, supporting
// multi-hop paths and input splits. No route is selected, stored, or substituted.
func ExecuteOrder(cur realm, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	return getImplementation().ExecuteOrder(0, cur, orderID, amountIn, routeArr, quoteArr)
}

// CleanupExpiredOrders refunds pending orders after their deadline.
// Anyone may call it.
//
// One call examines at most min(maxOrders, maxCleanupBatchSize) orders after
// startAfterOrderID, in ID order. It returns the number of orders expired and
// the cursor for the next call; repeat until the cursor is 0.
func CleanupExpiredOrders(cur realm, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	return getImplementation().CleanupExpiredOrders(0, cur, startAfterOrderID, maxOrders)
}

// SetProtocolFeeRate sets the protocol fee rate snapshotted into new orders,
// in basis points of gross output (0 to 1000, the router's swap fee bound).
// Admin or governance only.
func SetProtocolFeeRate(cur realm, protocolFeeRate int64) {
	getImplementation().SetProtocolFeeRate(0, cur, protocolFeeRate)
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
