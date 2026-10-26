package dca

// GetConfigJSON returns the configuration as JSON.
func GetConfigJSON() string {
	return getImplementation().GetConfigJSON()
}

// GetOrderJSON returns an active order as JSON, including its claimable
// output and executed rounds. Finished orders are deleted and return "".
func GetOrderJSON(orderID uint64) string {
	return getImplementation().GetOrderJSON(orderID)
}

// GetClaimable returns the output an order can claim now.
func GetClaimable(orderID uint64) int64 {
	return getImplementation().GetClaimable(orderID)
}

// GetOrderIDsByOwner returns up to count comma-separated active order IDs of
// owner, ascending and greater than startAfterID (0 starts from the first).
// Page by passing the last returned ID.
func GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string {
	return getImplementation().GetOrderIDsByOwner(owner, startAfterID, count)
}

// GetOrderIDsByGroup returns up to count comma-separated active order IDs of
// a group, ascending and greater than startAfterID. Page as GetOrderIDsByOwner.
func GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) string {
	return getImplementation().GetOrderIDsByGroup(groupID, startAfterID, count)
}

// GetGroupJSON returns a group as JSON, or "" if it does not exist.
func GetGroupJSON(groupID string) string {
	return getImplementation().GetGroupJSON(groupID)
}

// GetGroupIDs returns comma-separated group IDs in key order.
func GetGroupIDs(offset int, count int) string {
	return getImplementation().GetGroupIDs(offset, count)
}

// GetExecutableGroups returns up to count groups due now, oldest first,
// as comma-separated "<nextExecutionAt>|<groupID>" entries.
//
// Paging: start with cursor "",
// then pass the last entry back until fewer than count entries return.
// The cursor is a fixed schedule position,
// so groups executed between pages do not shift it.
func GetExecutableGroups(cursor string, count int) string {
	return getImplementation().GetExecutableGroups(cursor, count)
}

// GetExecutionQuote returns, as JSON, how the group's next round would trade
// now: its input, the executor's fee, the selected pool, the expected output
// after the router fee, and every candidate pool's quote or ineligibility
// reason. "" if the group does not exist.
// Keepers set amountOutMin from expectedAmountOut
// and pass amountIn as expectedAmountIn.
func GetExecutionQuote(groupID string) string {
	return getImplementation().GetExecutionQuote(groupID)
}

// GetPendingFee returns the unwithdrawn creation fees of a token.
func GetPendingFee(tokenPath string) int64 {
	return getImplementation().GetPendingFee(tokenPath)
}
