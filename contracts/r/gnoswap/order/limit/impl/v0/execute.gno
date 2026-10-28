package impl

import (
	"strconv"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/router"
)

// ExecuteOrder returns input consumed and Router-net output before the order fee.
func (l *limitOrderImpl) ExecuteOrder(_ int, rlm realm, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	prev := l.assertIsCall(0, rlm)

	order, err := l.getOrder(orderID)
	if err != nil {
		panic(err.Error())
	}

	result, err := l.executeOrder(0, rlm, order, amountIn, routeArr, quoteArr)
	if err != nil {
		panic(realmError(err).Error())
	}

	emitOrderFilled(prev.Address(), prev.PkgPath(), order, routeArr, quoteArr, result.actualInput, result.routerOutput, result.protocolFee)

	if result.protocolFee > 0 || result.forwardedProtocolFeeAmount > 0 || result.pendingProtocolFeeAmount > 0 {
		emitProtocolFeeCollected(
			prev.Address(),
			prev.PkgPath(),
			order,
			result.protocolFee,
			result.forwardedProtocolFeeAmount,
			result.pendingProtocolFeeAmount,
		)
	}

	if order.RemainingInput() == 0 {
		emitOrderCompleted(prev.Address(), prev.PkgPath(), order)
	}

	return result.actualInput, result.routerOutput
}

type orderExecutionResult struct {
	actualInput                int64
	routerOutput               int64
	protocolFee                int64
	forwardedProtocolFeeAmount int64
	pendingProtocolFeeAmount   int64
}

func (l *limitOrderImpl) executeOrder(_ int, rlm realm, order *plimit.Order, amountIn int64, routeArr, quoteArr string) (orderExecutionResult, error) {
	now := time.Now().Unix()
	if err := validateExecution(order, amountIn, now); err != nil {
		return orderExecutionResult{}, err
	}

	minOutput, err := order.GetMinimumOutput(amountIn)
	if err != nil {
		return orderExecutionResult{}, err
	}

	custody := lo.Address()
	inputBefore := common.BalanceOf(order.TokenIn(), custody)
	outputBefore := common.BalanceOf(order.TokenOut(), custody)
	routerAddress := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	common.SafeGRC20Approve(0, rlm, order.TokenIn(), routerAddress, amountIn)
	actualInputString, routerOutputString := router.ExactInSwapRoute(
		cross(rlm), order.TokenIn(), order.TokenOut(), strconv.FormatInt(amountIn, 10),
		routeArr, quoteArr, strconv.FormatInt(minOutput, 10), now+300, "",
	)
	common.SafeGRC20Approve(0, rlm, order.TokenIn(), routerAddress, 0)

	actualInput, err := parseRouterAmount(actualInputString)
	if err != nil || actualInput != amountIn {
		return orderExecutionResult{}, plimit.ErrInvalidFillAmount
	}

	routerOutput, err := parseRouterAmount(routerOutputString)
	if err != nil {
		return orderExecutionResult{}, plimit.ErrInsufficientOutput
	}

	inputAfter := common.BalanceOf(order.TokenIn(), custody)
	outputAfter := common.BalanceOf(order.TokenOut(), custody)

	if inputBefore < 0 || inputAfter < 0 || inputAfter > inputBefore || inputBefore-inputAfter != actualInput {
		return orderExecutionResult{}, plimit.ErrInvalidFillAmount
	}

	if outputBefore < 0 || outputAfter < outputBefore || outputAfter-outputBefore != routerOutput {
		return orderExecutionResult{}, plimit.ErrInsufficientOutput
	}

	protocolFeeBefore := order.ProtocolFee()
	if err := order.ApplyFill(amountIn, routerOutput, now); err != nil {
		return orderExecutionResult{}, err
	}

	protocolFee := order.ProtocolFee() - protocolFeeBefore
	userOutput := routerOutput - protocolFee

	if order.RemainingInput() == 0 {
		l.removeOrder(order)
	}

	// Finalize order state before paying the owner or collecting protocol fees.
	if userOutput > 0 {
		common.SafeGRC20Transfer(0, rlm, order.TokenOut(), order.Owner(), userOutput)
	}

	forwardedProtocolFeeAmount, pendingProtocolFeeAmount := l.collectProtocolFee(0, rlm, order.TokenOut(), protocolFee)

	return orderExecutionResult{
		actualInput:                actualInput,
		routerOutput:               routerOutput,
		protocolFee:                protocolFee,
		forwardedProtocolFeeAmount: forwardedProtocolFeeAmount,
		pendingProtocolFeeAmount:   pendingProtocolFeeAmount,
	}, nil
}
