package impl

import (
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	ufmt "gno.land/p/nt/ufmt/v0"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
)

func (l *limitOrderImpl) CreateOrder(_ int, rlm realm, tokenIn, tokenOut string, makingAmount, takingAmount, slippageBps, expiresAt int64) uint64 {
	prev := l.assertIsCall(0, rlm)

	assertIsNotHalted(halt.OperationExecute)

	order, err := l.createOrder(0, rlm, prev.Address(), tokenIn, tokenOut, makingAmount, takingAmount, slippageBps, expiresAt)
	if err != nil {
		panic(realmError(err).Error())
	}

	emitOrderCreated(prev.Address(), prev.PkgPath(), order)

	return order.ID()
}

func (l *limitOrderImpl) createOrder(_ int, rlm realm, owner address, tokenIn, tokenOut string, makingAmount, takingAmount, slippageBps, expiresAt int64) (*plimit.Order, error) {
	now := time.Now().Unix()

	orderID := l.store.GetNextOrderID()
	if orderID == ^uint64(0) {
		return nil, plimit.ErrAmountOverflow
	}

	config := l.store.GetConfig()

	max := config.MaxSlippageBps()
	if slippageBps < 0 || slippageBps > max {
		return nil, makeErrorWithDetails(errInvalidSlippage, ufmt.Sprintf("max %d bps, got %d bps", max, slippageBps))
	}

	order, err := plimit.NewOrder(orderID, owner, tokenIn, tokenOut, makingAmount, takingAmount, slippageBps, config.ExecutionFeeRate(), now, expiresAt)
	if err != nil {
		return nil, err
	}

	if err := l.validateCreateOrder(tokenIn, tokenOut, makingAmount, expiresAt, now); err != nil {
		return nil, err
	}

	if err := l.store.SetNextOrderID(0, rlm, orderID+1); err != nil {
		return nil, err
	}

	l.store.GetOrders().Set(plimit.OrderKey(orderID), order)
	l.store.GetOrdersByOwner().Set(plimit.OwnerOrderKey(owner, orderID), orderID)

	common.SafeGRC20TransferFrom(0, rlm, tokenIn, owner, lo.Address(), makingAmount)

	return order, nil
}

func (l *limitOrderImpl) removeOrder(order *plimit.Order) {
	l.store.GetOrders().Remove(plimit.OrderKey(order.ID()))
	l.store.GetOrdersByOwner().Remove(plimit.OwnerOrderKey(order.Owner(), order.ID()))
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

	if order.RemainingInput() <= 0 {
		panic(makeErrorWithDetails(errOrderNotActive, "order has no remaining input").Error())
	}

	expired := order.IsExpired(time.Now().Unix())
	refund := order.RefundInput()
	l.removeOrder(order)

	if refund > 0 {
		common.SafeGRC20Transfer(0, rlm, order.TokenIn(), order.Owner(), refund)
	}

	emitOrderRefunded(prev.Address(), prev.PkgPath(), order, refund, expired)

	return refund
}

// CleanupExpiredOrders bounds the number of pending records examined per scan.
// The cursor is the last examined ID and remains usable after that order is removed.
func (l *limitOrderImpl) CleanupExpiredOrders(_ int, rlm realm, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	prev := l.assertIsCall(0, rlm)

	assertIsNotHalted(halt.OperationWithdraw)

	if maxOrders <= 0 {
		return 0, 0
	}

	limit := int(l.store.GetConfig().MaxCleanupBatchSize())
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

	now := time.Now().Unix()
	expired := 0

	for _, orderID := range ids {
		order, err := l.getOrder(orderID)
		if err != nil {
			panic(err.Error())
		}

		isExpired := order.IsExpired(now)
		if !isExpired {
			continue
		}

		remaining := order.RemainingInput()
		if remaining > 0 {
			balance := common.BalanceOf(order.TokenIn(), lo.Address())
			if balance < remaining {
				emitOrderCleanupInsufficientBalance(prev.Address(), prev.PkgPath(), order, remaining, balance)
				continue
			}
		}

		refund := order.RefundInput()
		l.removeOrder(order)

		if refund > 0 {
			common.SafeGRC20Transfer(0, rlm, order.TokenIn(), order.Owner(), refund)
		}

		emitOrderRefunded(prev.Address(), prev.PkgPath(), order, refund, isExpired)

		expired++
	}

	if more {
		return expired, ids[len(ids)-1]
	}

	return expired, 0
}
