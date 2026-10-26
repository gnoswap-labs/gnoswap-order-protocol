package impl

import (
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
)

func (l *limitOrderImpl) CreateOrder(_ int, rlm realm, tokenIn, tokenOut string, amountIn, minAmountOut, slippageBps, expiredAt int64) uint64 {
	prev := l.assertIsCall(0, rlm)
	assertIsNotHalted(halt.OperationWithdraw)
	order, err := l.createOrder(0, rlm, prev.Address(), tokenIn, tokenOut, amountIn, minAmountOut, slippageBps, expiredAt)
	if err != nil {
		panic(realmError(err).Error())
	}
	emitOrderCreated(prev.Address(), prev.PkgPath(), order)
	return order.ID()
}

func (l *limitOrderImpl) createOrder(_ int, rlm realm, owner address, tokenIn, tokenOut string, amountIn, minAmountOut, slippageBps, expiredAt int64) (*plimit.Order, error) {
	now := time.Now().Unix()
	if err := l.validateCreateOrder(tokenIn, tokenOut, amountIn, minAmountOut, slippageBps, expiredAt, now); err != nil {
		return nil, err
	}
	orderID := l.store.GetNextOrderID()
	if orderID == ^uint64(0) {
		return nil, plimit.ErrAmountOverflow
	}
	feeRecipient := access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	order, err := plimit.NewOrder(orderID, owner, tokenIn, tokenOut, amountIn, minAmountOut, slippageBps, l.store.GetConfig().ExecutionFeeBps(), feeRecipient, now, expiredAt)
	if err != nil {
		return nil, err
	}

	l.lock(0, rlm)
	defer l.unlock(0, rlm)
	if err := l.store.SetNextOrderID(0, rlm, orderID+1); err != nil {
		return nil, err
	}
	l.store.GetOrders().Set(plimit.OrderKey(orderID), order)
	l.store.GetOrdersByOwner().Set(plimit.OwnerOrderKey(owner, orderID), orderID)
	common.SafeGRC20TransferFrom(0, rlm, tokenIn, owner, lo.Address(), amountIn)
	return order, nil
}

// CancelOrder returns the unsold input in the same transaction.
func (l *limitOrderImpl) CancelOrder(_ int, rlm realm, orderID uint64) int64 {
	prev := l.assertIsCall(0, rlm)
	assertIsNotHalted(halt.OperationWithdraw)
	order, err := l.getOrder(orderID)
	if err != nil {
		panic(err.Error())
	}
	assertIsOrderOwner(order, prev.Address())
	switch order.Status() {
	case plimit.OrderStatusExecuted:
		panic(makeErrorWithDetails(errAlreadyExecuted, "order is fully filled").Error())
	case plimit.OrderStatusCancelled:
		panic(makeErrorWithDetails(errAlreadyCancelled, "remaining input was refunded").Error())
	case plimit.OrderStatusExpired:
		panic(makeErrorWithDetails(errOrderExpired, "order was already refunded after expiry").Error())
	case plimit.OrderStatusActive:
	default:
		panic(makeErrorWithDetails(errOrderNotActive, "cannot cancel an inactive order").Error())
	}

	l.lock(0, rlm)
	defer l.unlock(0, rlm)
	refund := order.RefundInput()
	if order.IsExpired(time.Now().Unix()) {
		order.SetStatus(plimit.OrderStatusExpired)
	} else {
		order.SetStatus(plimit.OrderStatusCancelled)
	}
	if refund > 0 {
		common.SafeGRC20Transfer(0, rlm, order.TokenIn(), order.Owner(), refund)
	}
	emitOrderRefunded(prev.Address(), prev.PkgPath(), order, refund)
	return refund
}

// CleanupExpiredOrders bounds examined records, including unexpired/terminal ones.
// History is retained, so a cursor remains stable across fills and cancellations.
func (l *limitOrderImpl) CleanupExpiredOrders(_ int, rlm realm, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	prev := l.assertIsCall(0, rlm)
	assertIsNotHalted(halt.OperationWithdraw)
	if maxOrders <= 0 {
		return 0, 0
	}
	limit := int(l.store.GetConfig().MaxCleanupBatch())
	if maxOrders < limit {
		limit = maxOrders
	}
	ids := make([]uint64, 0, limit)
	more := false
	l.store.GetOrders().Iterate(plimit.OrderKey(startAfterOrderID), "", func(_ string, value any) bool {
		order := value.(*plimit.Order)
		if order.ID() <= startAfterOrderID {
			return false
		}
		if len(ids) == limit {
			more = true
			return true
		}
		ids = append(ids, order.ID())
		return false
	})

	l.lock(0, rlm)
	defer l.unlock(0, rlm)
	now := time.Now().Unix()
	expired := 0
	for _, orderID := range ids {
		order, err := l.getOrder(orderID)
		if err != nil {
			panic(err.Error())
		}
		if order.Status() != plimit.OrderStatusActive || !order.IsExpired(now) {
			continue
		}
		refund := order.RefundInput()
		order.SetStatus(plimit.OrderStatusExpired)
		if refund > 0 {
			common.SafeGRC20Transfer(0, rlm, order.TokenIn(), order.Owner(), refund)
		}
		emitOrderRefunded(prev.Address(), prev.PkgPath(), order, refund)
		expired++
	}
	if more {
		return expired, ids[len(ids)-1]
	}
	return expired, 0
}
