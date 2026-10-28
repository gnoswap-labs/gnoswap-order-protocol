package limit

import (
	plimit "gno.land/p/gnoswap/order/limit/v0"
	rotree "gno.land/p/nt/bptree/rotree/v0"
)

// GetOrder returns a detached pending order, or nil after it is settled.
func GetOrder(orderID uint64) *plimit.Order {
	return getImplementation().GetOrder(orderID)
}

// GetConfig returns a detached copy of the current global configuration.
func GetConfig() *plimit.Config {
	return getImplementation().GetConfig()
}

// GetOrders returns a live read-only view of pending orders keyed by OrderKey.
// Each order read from the view is detached from stored state.
func GetOrders() *rotree.ReadOnlyTree {
	return getImplementation().GetOrders()
}

// GetOrdersByOwner returns the read-only pending OwnerOrderKey -> orderID index.
// Callers iterate an owner's OwnerOrderPrefix range and choose their page size.
func GetOrdersByOwner() *rotree.ReadOnlyTree {
	return getImplementation().GetOrdersByOwner()
}

// GetPendingExecutionFeeAmount returns execution fees held for tokenPath until the
// protocol fee realm accepts them. A later fill with the same output token retries collection.
func GetPendingExecutionFeeAmount(tokenPath string) int64 {
	return getImplementation().GetPendingExecutionFeeAmount(tokenPath)
}
