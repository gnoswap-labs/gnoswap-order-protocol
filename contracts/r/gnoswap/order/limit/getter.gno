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
