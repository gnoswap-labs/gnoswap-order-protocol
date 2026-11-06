package dca

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
)

// GetConfig returns a copy of the configuration.
func GetConfig() *pdca.Config {
	return getImplementation().GetConfig()
}

// GetOrder returns a copy of an active order.
// Finished orders are deleted and return an error.
func GetOrder(orderID uint64) (*pdca.Order, error) {
	return getImplementation().GetOrder(orderID)
}

// GetClaimableAmount returns the output an order can claim now.
func GetClaimableAmount(orderID uint64) int64 {
	return getImplementation().GetClaimableAmount(orderID)
}

// GetOrderIDsByOwner returns up to count active order IDs of owner,
// ascending and greater than startAfterID (0 starts from the first).
// Page by passing the last returned ID.
func GetOrderIDsByOwner(owner address, startAfterID uint64, count int) []uint64 {
	return getImplementation().GetOrderIDsByOwner(owner, startAfterID, count)
}

// GetOrderIDsByGroup returns up to count active order IDs of a group,
// ascending and greater than startAfterID. Page as GetOrderIDsByOwner.
func GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) []uint64 {
	return getImplementation().GetOrderIDsByGroup(groupID, startAfterID, count)
}

// GetGroup returns a copy of a group.
func GetGroup(groupID string) (*pdca.Group, error) {
	return getImplementation().GetGroup(groupID)
}

// GetGroupIDs returns group IDs in key order.
func GetGroupIDs(offset int, count int) []string {
	return getImplementation().GetGroupIDs(offset, count)
}

// GetExecutableGroups returns copies of up to count groups due now,
// oldest first.
//
// Paging: start with cursor "",
// then pass pdca.FormatScheduleCursor of the last group back
// until fewer than count groups return.
// The cursor is a fixed schedule position,
// so groups executed between pages do not shift it.
func GetExecutableGroups(cursor string, count int) ([]*pdca.Group, error) {
	return getImplementation().GetExecutableGroups(cursor, count)
}

// GetExecutionLogs returns copies of up to count of an active order's
// unreleased execution logs, oldest first: each covers up to three rounds,
// [FirstRound, LastRound], and the input the order sells in each. A log is
// released once all of its rounds executed and the order is claimed;
// the rounds' swap results are in the DCAGroupExecuted events.
func GetExecutionLogs(orderID uint64, count int) ([]*pdca.ExecutionLog, error) {
	return getImplementation().GetExecutionLogs(orderID, count)
}

// GetPendingExecutionFeeAmount returns the execution fee of tokenPath held
// by this realm because the protocol fee realm could not accept it yet.
// It is forwarded by the next execution that collects the same token.
func GetPendingExecutionFeeAmount(tokenPath string) int64 {
	return getImplementation().GetPendingExecutionFeeAmount(tokenPath)
}

// GetExecutionQuote returns, as JSON, how the group's next round would trade
// now: its input, the selected pool, the expected router output, the
// execution fee taken from that output, the output left for the orders, and
// every candidate pool's quote or ineligibility reason.
// minAmountPerExecution is the smallest order of the round:
// the round reverts unless that order is credited at least one unit of output.
// "" if the group does not exist.
// Keepers set amountOutMin from expectedAmountOut
// and pass amountIn as expectedAmountIn.
func GetExecutionQuote(groupID string) string {
	return getImplementation().GetExecutionQuote(groupID)
}

// IsWhitelistedPool reports whether rounds may trade on poolPath.
func IsWhitelistedPool(poolPath string) bool {
	return getImplementation().IsWhitelistedPool(poolPath)
}

// GetWhitelistedPools returns up to count whitelisted pool paths
// in key order, skipping the first offset.
func GetWhitelistedPools(offset int, count int) []string {
	return getImplementation().GetWhitelistedPools(offset, count)
}
