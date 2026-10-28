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
		"makingAmount", utils.FormatInt(order.MakingAmount()), "takingAmount", utils.FormatInt(order.TakingAmount()),
		"slippageBps", utils.FormatInt(order.SlippageBps()),
		"createdAt", utils.FormatInt(order.CreatedAt()), "expiresAt", utils.FormatInt(order.ExpiresAt()),
		"protocolFeeRate", utils.FormatInt(order.ProtocolFeeRate()),
	)
}

func emitOrderFilled(prevAddr address, prevRealm string, order *plimit.Order, routeArr, quoteArr string, amountIn, routerOutput, protocolFee int64) {
	chain.Emit(
		"LimitOrderFilled",
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"owner", order.Owner().String(), "orderId", utils.FormatUint(order.ID()),
		"routeArr", routeArr, "quoteArr", quoteArr,
		"tokenIn", order.TokenIn(), "tokenOut", order.TokenOut(),
		"amountIn", utils.FormatInt(amountIn), "routerNetOutput", utils.FormatInt(routerOutput),
		"userOutput", utils.FormatInt(routerOutput-protocolFee), "protocolFee", utils.FormatInt(protocolFee),
		"filledInput", utils.FormatInt(order.FilledInput()), "remainingInput", utils.FormatInt(order.RemainingInput()),
		"grossOutput", utils.FormatInt(order.GrossOutput()), "cumulativeProtocolFee", utils.FormatInt(order.ProtocolFee()),
	)
}

func emitProtocolFeeCollected(
	prevAddr address,
	prevRealm string,
	order *plimit.Order,
	protocolFeeAmount int64,
	forwardedAmount int64,
	pendingAmount int64,
) {
	chain.Emit(
		"LimitProtocolFeeCollected",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"tokenPath", order.TokenOut(),
		"protocolFeeAmount", utils.FormatInt(protocolFeeAmount),
		"forwardedAmount", utils.FormatInt(forwardedAmount),
		"pendingAmount", utils.FormatInt(pendingAmount),
	)
}

func emitOrderCompleted(prevAddr address, prevRealm string, order *plimit.Order) {
	chain.Emit(
		"LimitOrderCompleted",
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"owner", order.Owner().String(), "orderId", utils.FormatUint(order.ID()),
		"filledInput", utils.FormatInt(order.FilledInput()), "refundedInput", utils.FormatInt(order.RefundedInput()),
		"grossOutput", utils.FormatInt(order.GrossOutput()), "cumulativeProtocolFee", utils.FormatInt(order.ProtocolFee()),
		"userOutput", utils.FormatInt(order.GrossOutput()-order.ProtocolFee()),
	)
}

func emitOrderRefunded(prevAddr address, prevRealm string, order *plimit.Order, refund int64, expired bool) {
	name := "LimitOrderCancelled"
	if expired {
		name = "LimitOrderExpired"
	}

	chain.Emit(
		name,
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"owner", order.Owner().String(), "orderId", utils.FormatUint(order.ID()),
		"tokenIn", order.TokenIn(), "tokenOut", order.TokenOut(),
		"refundIn", utils.FormatInt(refund), "refundedInput", utils.FormatInt(order.RefundedInput()),
		"filledInput", utils.FormatInt(order.FilledInput()), "remainingInput", utils.FormatInt(order.RemainingInput()),
		"grossOutput", utils.FormatInt(order.GrossOutput()), "cumulativeProtocolFee", utils.FormatInt(order.ProtocolFee()),
		"userOutput", utils.FormatInt(order.GrossOutput()-order.ProtocolFee()),
	)
}

func emitConfigUpdated(prevAddr address, prevRealm, key, previous, next string) {
	chain.Emit(
		"LimitOrderConfigUpdated",
		"prevAddr", prevAddr.String(), "prevRealm", prevRealm,
		"key", key, "prevValue", previous, "newValue", next,
	)
}

func emitProtocolFeeRateChanged(prevAddr address, prevRealm string, previousProtocolFeeRate int64, protocolFeeRate int64) {
	chain.Emit(
		"LimitProtocolFeeRateChanged",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"previousProtocolFeeRate", utils.FormatInt(previousProtocolFeeRate),
		"protocolFeeRate", utils.FormatInt(protocolFeeRate),
	)
}
