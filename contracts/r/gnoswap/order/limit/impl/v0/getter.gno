package impl

import (
	plimit "gno.land/p/gnoswap/order/limit/v0"
	rotree "gno.land/p/nt/bptree/rotree/v0"
)

func (l *limitOrderImpl) GetOrder(orderID uint64) *plimit.Order {
	value := l.store.GetOrders().Get(plimit.OrderKey(orderID))
	if value == nil {
		return nil
	}

	return value.(*plimit.Order).Clone()
}

func (l *limitOrderImpl) GetConfig() *plimit.Config {
	config := *l.store.GetConfig()

	return &config
}

func (l *limitOrderImpl) GetOrders() *rotree.ReadOnlyTree {
	return rotree.Wrap(l.store.GetOrders(), cloneOrderEntry)
}

func (l *limitOrderImpl) GetOrdersByOwner() *rotree.ReadOnlyTree {
	return rotree.Wrap(l.store.GetOrdersByOwner(), nil)
}

func (l *limitOrderImpl) GetPendingExecutionFeeAmount(tokenPath string) int64 {
	return getPendingExecutionFeeAmount(l.store.GetPendingExecutionFees(), tokenPath)
}

func cloneOrderEntry(value any) any {
	if value == nil {
		return nil
	}

	return value.(*plimit.Order).Clone()
}
