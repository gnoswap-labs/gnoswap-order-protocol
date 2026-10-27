package impl

import (
	"chain"
	"strconv"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/router"
)

// ExecuteOrder returns input consumed and Router-net output before the order fee.
func (l *limitOrderImpl) ExecuteOrder(_ int, rlm realm, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	prev := l.assertIsCall(0, rlm)
	assertIsNotHalted(halt.OperationExecute, halt.OperationWithdraw)
	assertIsAuthorizedKeeper(rlm.PkgPath(), prev.Address())
	order, err := l.getOrder(orderID)
	if err != nil {
		panic(err.Error())
	}
	actualInput, routerOutput, fee, err := l.executeOrder(0, rlm, order, amountIn, routeArr, quoteArr)
	if err != nil {
		panic(realmError(err).Error())
	}
	emitOrderFilled(prev.Address(), prev.PkgPath(), order, routeArr, quoteArr, actualInput, routerOutput, fee)
	if order.Status() == plimit.OrderStatusExecuted {
		emitOrderCompleted(prev.Address(), prev.PkgPath(), order)
	}
	return actualInput, routerOutput
}

func (l *limitOrderImpl) executeOrder(_ int, rlm realm, order *plimit.Order, amountIn int64, routeArr, quoteArr string) (int64, int64, int64, error) {
	now := time.Now().Unix()
	if err := validateExecution(order, amountIn, now); err != nil {
		return 0, 0, 0, err
	}
	minOutput, err := order.GetMinimumOutput(amountIn)
	if err != nil {
		return 0, 0, 0, err
	}

	if err := validateRoutePaths(routeArr, order.TokenIn(), order.TokenOut()); err != nil {
		return 0, 0, 0, err
	}
	custody := lo.Address()
	// Pull only this fill, as the proxy identity already approved by the owner.
	// Any later failure must panic at the public entry point to roll back the pull.
	common.SafeGRC20TransferFrom(0, rlm, order.TokenIn(), order.Owner(), custody, amountIn)
	inputBefore := common.BalanceOf(order.TokenIn(), custody)
	outputBefore := common.BalanceOf(order.TokenOut(), custody)
	routerAddr := chain.PackageAddress("gno.land/r/gnoswap/router")
	common.SafeGRC20Approve(0, rlm, order.TokenIn(), routerAddr, amountIn)
	actualInputString, routerOutputString := router.ExactInSwapRoute(
		cross(rlm), order.TokenIn(), order.TokenOut(), strconv.FormatInt(amountIn, 10),
		routeArr, quoteArr, strconv.FormatInt(minOutput, 10), now+300, "",
	)
	common.SafeGRC20Approve(0, rlm, order.TokenIn(), routerAddr, 0)
	actualInput, err := parseRouterAmount(actualInputString)
	if err != nil || actualInput != amountIn {
		return 0, 0, 0, plimit.ErrInvalidFillAmount
	}
	routerOutput, err := parseRouterAmount(routerOutputString)
	if err != nil {
		return 0, 0, 0, plimit.ErrInsufficientOutput
	}
	inputAfter := common.BalanceOf(order.TokenIn(), custody)
	outputAfter := common.BalanceOf(order.TokenOut(), custody)
	if inputBefore < 0 || inputAfter < 0 || inputAfter > inputBefore || inputBefore-inputAfter != actualInput {
		return 0, 0, 0, plimit.ErrInvalidFillAmount
	}
	if outputBefore < 0 || outputAfter < outputBefore || outputAfter-outputBefore != routerOutput {
		return 0, 0, 0, plimit.ErrInsufficientOutput
	}

	feeBefore := order.ExecutionFee()
	if err := order.ApplyFill(amountIn, routerOutput, now); err != nil {
		return 0, 0, 0, err
	}
	fee := order.ExecutionFee() - feeBefore
	userOutput := routerOutput - fee
	// Pure model updates are persisted before either external payment.
	if userOutput > 0 {
		common.SafeGRC20Transfer(0, rlm, order.TokenOut(), order.Owner(), userOutput)
	}
	if fee > 0 {
		common.SafeGRC20Transfer(0, rlm, order.TokenOut(), l.store.GetConfig().FeeRecipient(), fee)
	}
	return actualInput, routerOutput, fee, nil
}
