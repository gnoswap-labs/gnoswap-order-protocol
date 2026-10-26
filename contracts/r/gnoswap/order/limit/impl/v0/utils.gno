package impl

import (
	"strconv"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/r/gnoswap/common"
)

func (l *limitOrderImpl) getOrder(orderID uint64) (*plimit.Order, error) {
	value := l.store.GetOrders().Get(plimit.OrderKey(orderID))
	if value == nil {
		return nil, makeErrorWithDetails(errOrderNotFound, strconv.FormatUint(orderID, 10))
	}
	order, ok := value.(*plimit.Order)
	if !ok || order == nil {
		return nil, makeErrorWithDetails(errInvalidState, "invalid stored order")
	}
	return order, nil
}

func (l *limitOrderImpl) validateCreateOrder(tokenIn, tokenOut string, amountIn, minAmountOut, slippageBps, expiredAt, now int64) error {
	if tokenIn == "" {
		return makeErrorWithDetails(errInvalidTokenIn, "empty registry key")
	}
	if tokenOut == "" {
		return makeErrorWithDetails(errInvalidTokenOut, "empty registry key")
	}
	if tokenIn == tokenOut {
		return makeErrorWithDetails(errSameToken, tokenIn)
	}
	if err := common.ValidateRegistered(tokenIn); err != nil {
		return makeErrorWithDetails(errInvalidTokenIn, err.Error())
	}
	if err := common.ValidateRegistered(tokenOut); err != nil {
		return makeErrorWithDetails(errInvalidTokenOut, err.Error())
	}
	if amountIn <= 0 {
		return plimit.ErrInvalidAmountIn
	}
	if minAmountOut <= 0 {
		return plimit.ErrInvalidMinAmountOut
	}
	if slippageBps < 0 || slippageBps > plimit.MaxSlippageBps {
		return plimit.ErrInvalidSlippage
	}
	if len(candidatePools(tokenIn, tokenOut)) == 0 {
		return makeErrorWithDetails(errPoolNotFound, tokenIn+":"+tokenOut)
	}
	config := l.store.GetConfig()
	if expiredAt <= now || expiredAt-now < config.MinOrderDuration() {
		return makeErrorWithDetails(errDeadlineTooShort, "order expires before minimum duration")
	}
	if expiredAt-now > config.MaxOrderDuration() {
		return makeErrorWithDetails(errDeadlineTooLong, "order exceeds maximum duration")
	}
	return nil
}

func validateExecution(order *plimit.Order, amountIn, now int64) error {
	if order.Status() != plimit.OrderStatusActive {
		return plimit.ErrOrderNotActive
	}
	if order.IsExpired(now) {
		return plimit.ErrOrderExpired
	}
	if amountIn <= 0 || amountIn > order.RemainingInput() {
		return plimit.ErrInvalidFillAmount
	}
	return nil
}

func parseRouterAmount(value string) (int64, error) {
	amount, err := strconv.ParseInt(value, 10, 64)
	if err != nil || amount < 0 {
		return 0, plimit.ErrInvalidFillAmount
	}
	return amount, nil
}
