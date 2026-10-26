package impl

import (
	"chain"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/p/gnoswap/utils/v1"
)

func emitOrderCreated(prevAddr address, prevRealm string, order *plimit.Order) {
	chain.Emit(
		"LimitOrderCreated",
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"owner", order.Owner().String(), "orderId", utils.FormatUint(order.ID()),
		"tokenIn", order.TokenIn(), "tokenOut", order.TokenOut(),
		"amountIn", utils.FormatInt(order.AmountIn()), "minAmountOut", utils.FormatInt(order.MinAmountOut()),
		"slippageBps", utils.FormatInt(order.SlippageBps()),
		"createdAt", utils.FormatInt(order.CreatedAt()), "expiredAt", utils.FormatInt(order.ExpiredAt()),
		"feeBps", utils.FormatInt(order.FeeBps()), "feeRecipient", order.FeeRecipient().String(),
	)
}

func emitOrderFilled(prevAddr address, prevRealm string, order *plimit.Order, poolPath string, amountIn, routerOutput, fee int64) {
	chain.Emit(
		"LimitOrderFilled",
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"owner", order.Owner().String(), "orderId", utils.FormatUint(order.ID()), "poolPath", poolPath,
		"tokenIn", order.TokenIn(), "tokenOut", order.TokenOut(),
		"amountIn", utils.FormatInt(amountIn), "routerNetOutput", utils.FormatInt(routerOutput),
		"userOutput", utils.FormatInt(routerOutput-fee), "executionFee", utils.FormatInt(fee),
		"filledInput", utils.FormatInt(order.FilledInput()), "remainingInput", utils.FormatInt(order.RemainingInput()),
		"grossOutput", utils.FormatInt(order.GrossOutput()), "cumulativeExecutionFee", utils.FormatInt(order.ExecutionFee()),
	)
}

func emitOrderCompleted(prevAddr address, prevRealm string, order *plimit.Order) {
	chain.Emit(
		"LimitOrderCompleted",
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"owner", order.Owner().String(), "orderId", utils.FormatUint(order.ID()),
		"filledInput", utils.FormatInt(order.FilledInput()), "refundedInput", utils.FormatInt(order.RefundedInput()),
		"grossOutput", utils.FormatInt(order.GrossOutput()), "cumulativeExecutionFee", utils.FormatInt(order.ExecutionFee()),
		"userOutput", utils.FormatInt(order.GrossOutput()-order.ExecutionFee()), "status", order.Status().String(),
	)
}

func emitOrderRefunded(prevAddr address, prevRealm string, order *plimit.Order, refund int64) {
	name := "LimitOrderCancelled"
	if order.Status() == plimit.OrderStatusExpired {
		name = "LimitOrderExpired"
	}
	chain.Emit(
		name,
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"owner", order.Owner().String(), "orderId", utils.FormatUint(order.ID()),
		"tokenIn", order.TokenIn(), "tokenOut", order.TokenOut(),
		"refundIn", utils.FormatInt(refund), "refundedInput", utils.FormatInt(order.RefundedInput()),
		"filledInput", utils.FormatInt(order.FilledInput()), "remainingInput", utils.FormatInt(order.RemainingInput()),
		"grossOutput", utils.FormatInt(order.GrossOutput()), "cumulativeExecutionFee", utils.FormatInt(order.ExecutionFee()),
		"userOutput", utils.FormatInt(order.GrossOutput()-order.ExecutionFee()), "status", order.Status().String(),
	)
}

func emitConfigUpdated(prevAddr address, prevRealm, key string, previous, next int64) {
	chain.Emit(
		"LimitOrderConfigUpdated",
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"key", key, "prevValue", utils.FormatInt(previous), "newValue", utils.FormatInt(next),
	)
}
