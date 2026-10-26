package limit

// GetOrderJSON returns an order as JSON, including terminal orders,
// or "" if it does not exist.
func GetOrderJSON(orderID uint64) string {
	return getImplementation().GetOrderJSON(orderID)
}

// GetConfigJSON returns the configuration as JSON.
func GetConfigJSON() string {
	return getImplementation().GetConfigJSON()
}

// GetOrderIDs returns up to count comma-separated order IDs, including
// terminal orders, ascending and greater than startAfterID
// (0 starts from the first). Page by passing the last returned ID.
func GetOrderIDs(startAfterID uint64, count int) string {
	return getImplementation().GetOrderIDs(startAfterID, count)
}

// GetOrderIDsByOwner returns up to count comma-separated order IDs of owner,
// including terminal orders. Page as GetOrderIDs.
func GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string {
	return getImplementation().GetOrderIDsByOwner(owner, startAfterID, count)
}

// GetExecutionQuote returns, as JSON, how ExecuteOrder(orderID, amountIn)
// would trade now: the best executable direct pool, input, Router-net output,
// order fee, owner-net output, owner minimum, and any ineligibility reason.
// amountIn 0 quotes the remaining input. It includes halt restrictions but
// does not check caller authorization, execute a swap, or reserve liquidity.
func GetExecutionQuote(orderID uint64, amountIn int64) string {
	return getImplementation().GetExecutionQuote(orderID, amountIn)
}
