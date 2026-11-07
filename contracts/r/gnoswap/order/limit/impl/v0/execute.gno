package impl

import (
	"strconv"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/router"
)

// ExecuteOrder returns input consumed and Router-net output before the order fee.
func (l *limitOrderImpl) ExecuteOrder(_ int, rlm realm, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	return l.executeAndEmit(0, rlm, orderID, amountIn, routeArr, quoteArr, "", false)
}

// ExecuteOrderSingle returns actual input and Router-net output, allowing the
// pool to stop before maxAmountIn when a nonzero price limit is reached.
func (l *limitOrderImpl) ExecuteOrderSingle(_ int, rlm realm, orderID uint64, maxAmountIn int64, route, sqrtPriceLimitX96 string) (int64, int64) {
	return l.executeAndEmit(0, rlm, orderID, maxAmountIn, route, "100", sqrtPriceLimitX96, true)
}

func (l *limitOrderImpl) executeAndEmit(_ int, rlm realm, orderID uint64, amountIn int64, routeArr, quoteArr, sqrtPriceLimitX96 string, singleHop bool) (int64, int64) {
	prev := l.assertIsCall(0, rlm)

	assertIsNotHalted(halt.OperationExecute)

	selector := keeper.SelectorExecuteOrder
	if singleHop {
		selector = keeper.SelectorExecuteOrderSingle
	}

	assertIsAuthorizedKeeper(rlm.PkgPath(), selector, prev.Address())

	order, err := l.getOrder(orderID)
	if err != nil {
		panic(err.Error())
	}

	result, err := l.executeOrder(0, rlm, order, amountIn, routeArr, quoteArr, sqrtPriceLimitX96, singleHop)
	if err != nil {
		panic(realmError(err).Error())
	}

	emitOrderFilled(prev.Address(), prev.PkgPath(), order, routeArr, quoteArr, result.actualInput, result.routerOutput, result.executionFeeAmount)

	if result.executionFeeAmount > 0 || result.forwardedExecutionFeeAmount > 0 || result.pendingExecutionFeeAmount > 0 {
		emitExecutionFeeCollected(
			prev.Address(),
			prev.PkgPath(),
			order,
			result.executionFeeAmount,
			result.forwardedExecutionFeeAmount,
			result.pendingExecutionFeeAmount,
		)
	}

	if order.RemainingInput() == 0 {
		emitOrderCompleted(prev.Address(), prev.PkgPath(), order)
	}

	return result.actualInput, result.routerOutput
}

type orderExecutionResult struct {
	actualInput                 int64
	routerOutput                int64
	executionFeeAmount          int64
	forwardedExecutionFeeAmount int64
	pendingExecutionFeeAmount   int64
}

func (l *limitOrderImpl) executeOrder(_ int, rlm realm, order *plimit.Order, amountIn int64, routeArr, quoteArr, sqrtPriceLimitX96 string, singleHop bool) (orderExecutionResult, error) {
	now := time.Now().Unix()
	if err := validateExecution(order, amountIn, now); err != nil {
		return orderExecutionResult{}, err
	}

	// Single-hop consumption is unknown until the pool reaches its price limit.
	// ApplyFill below enforces the owner-net minimum on that actual input.
	minOutput := int64(0)

	if !singleHop {
		var err error

		minOutput, err = order.GetMinimumOutput(amountIn)
		if err != nil {
			return orderExecutionResult{}, err
		}
	}

	custody := lo.Address()
	inputBefore := common.BalanceOf(order.TokenIn(), custody)
	outputBefore := common.BalanceOf(order.TokenOut(), custody)
	routerAddress := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	common.SafeGRC20Approve(0, rlm, order.TokenIn(), routerAddress, amountIn)

	var actualInputString, routerOutputString string
	if singleHop {
		actualInputString, routerOutputString = router.ExactInSingleSwapRoute(
			cross(rlm), order.TokenIn(), order.TokenOut(), strconv.FormatInt(amountIn, 10),
			routeArr, "0", sqrtPriceLimitX96, now, "",
		)
	} else {
		actualInputString, routerOutputString = router.ExactInSwapRoute(
			cross(rlm), order.TokenIn(), order.TokenOut(), strconv.FormatInt(amountIn, 10),
			routeArr, quoteArr, strconv.FormatInt(minOutput, 10), now, "",
		)
	}

	common.SafeGRC20Approve(0, rlm, order.TokenIn(), routerAddress, 0)

	actualInput, err := parseRouterAmount(actualInputString)
	if err != nil || actualInput <= 0 || actualInput > amountIn || (!singleHop && actualInput != amountIn) {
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

	executionFeeBefore := order.ExecutionFee()
	if err := order.ApplyFill(actualInput, routerOutput, now); err != nil {
		return orderExecutionResult{}, err
	}

	executionFeeAmount := order.ExecutionFee() - executionFeeBefore
	userOutput := routerOutput - executionFeeAmount

	if order.RemainingInput() == 0 {
		l.removeOrder(order)
	}

	// Finalize order state before paying the owner or collecting the execution fee.
	if userOutput > 0 {
		common.SafeGRC20Transfer(0, rlm, order.TokenOut(), order.Owner(), userOutput)
	}

	forwardedExecutionFeeAmount, pendingExecutionFeeAmount := l.collectExecutionFee(0, rlm, order.TokenOut(), executionFeeAmount)

	return orderExecutionResult{
		actualInput:                 actualInput,
		routerOutput:                routerOutput,
		executionFeeAmount:          executionFeeAmount,
		forwardedExecutionFeeAmount: forwardedExecutionFeeAmount,
		pendingExecutionFeeAmount:   pendingExecutionFeeAmount,
	}, nil
}
