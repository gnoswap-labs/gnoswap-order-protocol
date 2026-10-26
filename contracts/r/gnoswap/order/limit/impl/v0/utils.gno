package impl

import (
	"strconv"
	"strings"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/r/gnoswap/common"
	pl "gno.land/r/gnoswap/pool"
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

func (l *limitOrderImpl) validateCreateOrder(poolPath, tokenIn, tokenOut string, amountIn, minAmountOut, slippageBps, expiredAt, now int64) error {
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
	if err := validatePoolAndTokens(poolPath, tokenIn, tokenOut); err != nil {
		return err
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

func validatePoolAndTokens(poolPath, tokenIn, tokenOut string) error {
	parts := strings.Split(poolPath, ":")
	if len(parts) != 3 || parts[0] == "" || parts[1] == "" || parts[0] == parts[1] {
		return makeErrorWithDetails(errInvalidPoolPath, poolPath)
	}
	feeValue, err := strconv.ParseUint(parts[2], 10, 32)
	if err != nil || pl.GetPoolPath(parts[0], parts[1], uint32(feeValue)) != poolPath {
		return makeErrorWithDetails(errInvalidPoolPath, poolPath)
	}
	value := pl.GetPools().Get(poolPath)
	pool, ok := value.(*pl.Pool)
	if !ok || pool == nil {
		return makeErrorWithDetails(errPoolNotFound, poolPath)
	}
	if pool.PoolPath() != poolPath || pool.Token0Path() != parts[0] || pool.Token1Path() != parts[1] {
		return makeErrorWithDetails(errInvalidPoolPath, poolPath)
	}
	forward := tokenIn == pool.Token0Path() && tokenOut == pool.Token1Path()
	reverse := tokenIn == pool.Token1Path() && tokenOut == pool.Token0Path()
	if !forward && !reverse {
		return makeErrorWithDetails(errTokenPoolMismatch, poolPath)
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

// The order fixes the pool, while the route follows its input direction.
func buildOrderRoutePath(order *plimit.Order) string {
	poolPath := order.PoolPath()
	separator := strings.LastIndex(poolPath, ":")
	return order.TokenIn() + ":" + order.TokenOut() + poolPath[separator:]
}

func parseRouterAmount(value string) (int64, error) {
	amount, err := strconv.ParseInt(value, 10, 64)
	if err != nil || amount < 0 {
		return 0, plimit.ErrInvalidFillAmount
	}
	return amount, nil
}
