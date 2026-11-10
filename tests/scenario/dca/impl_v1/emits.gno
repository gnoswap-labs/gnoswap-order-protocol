package impl

import (
	"chain"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	"gno.land/p/gnoswap/utils/v1"
)

// Events carry the accumulator state
// (accumulatedOutputPerAmountX128, round, orderAmount),
// so indexers can compute claimable amounts without querying state:
//
//	amountPerExecution * (acc(min(round, endRound)) - debtX128) / 2^128

func emitGroupCreated(prevAddr address, prevRealm string, group *pdca.Group) {
	chain.Emit(
		"DCAGroupCreated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"groupId", group.ID(),
		"inputToken", group.InputToken(),
		"outputToken", group.OutputToken(),
		"interval", utils.FormatInt(group.Interval()),
		"slotOffset", utils.FormatInt(group.SlotOffset()),
		"nextExecutionTimestamp", utils.FormatInt(group.NextExecutionTimestamp()),
	)
}

// emitOrderCreated reports a new order. referenceAmountOut is the output of
// selling the whole deposit at once when the order was placed, net of the
// execution fee at the rate then in effect (see quoteReferenceAmountOut),
// 0 when no pool could absorb it.
func emitOrderCreated(
	prevAddr address,
	prevRealm string,
	order *pdca.Order,
	group *pdca.Group,
	depositAmount int64,
	referenceAmountOut int64,
) {
	chain.Emit(
		"DCAOrderCreated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"owner", order.Owner().String(),
		"groupId", order.GroupID(),
		"inputToken", group.InputToken(),
		"outputToken", group.OutputToken(),
		"interval", utils.FormatInt(group.Interval()),
		"slotOffset", utils.FormatInt(group.SlotOffset()),
		"amountPerExecution", utils.FormatInt(order.AmountPerExecution()),
		"executionCount", utils.FormatInt(order.ExecutionCount()),
		"depositAmount", utils.FormatInt(depositAmount),
		"startRound", utils.FormatUint(order.StartRound()),
		"endRound", utils.FormatUint(order.EndRound()),
		"debtX128", order.DebtX128().ToString(),
		"executionLogCount", utils.FormatInt(order.ExecutionLogCount()),
		"groupOrderAmount", utils.FormatInt(group.OrderAmount()),
		"groupNextExecutionTimestamp", utils.FormatInt(group.NextExecutionTimestamp()),
		"referenceAmountOut", utils.FormatInt(referenceAmountOut),
	)
}

func emitGroupExecuted(prevAddr address, prevRealm string, group *pdca.Group, result groupRoundResult) {
	chain.Emit(
		"DCAGroupExecuted",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"groupId", group.ID(),
		"poolPath", result.poolPath,
		"inputToken", group.InputToken(),
		"outputToken", group.OutputToken(),
		"round", utils.FormatUint(group.Round()),
		"executedAmountIn", utils.FormatInt(result.executedAmountIn),
		"swapAmountOut", utils.FormatInt(result.swapAmountOut),
		"executionFeeAmount", utils.FormatInt(result.executionFeeAmount),
		"executedAmountOut", utils.FormatInt(result.executedAmountOut),
		"executionFeeRate", utils.FormatInt(result.executionFeeRate),
		"accumulatedOutputPerAmountX128", group.AccumulatedOutputPerAmountX128().ToString(),
		"endedOrderAmount", utils.FormatInt(result.endedOrderAmount),
		"nextOrderAmount", utils.FormatInt(group.OrderAmount()),
		"scheduledTimestamp", utils.FormatInt(result.scheduledTimestamp),
		"executionTimestamp", utils.FormatInt(result.executionTimestamp),
		"nextExecutionTimestamp", utils.FormatInt(group.NextExecutionTimestamp()),
	)
}

func emitGroupOrdersClaimed(
	prevAddr address,
	prevRealm string,
	groupID string,
	examinedOrderCount int,
	claimedOrderCount int,
	releasedExecutionLogCount int64,
	nextCursor uint64,
) {
	chain.Emit(
		"DCAGroupOrdersClaimed",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"groupId", groupID,
		"examinedOrderCount", utils.FormatInt(int64(examinedOrderCount)),
		"claimedOrderCount", utils.FormatInt(int64(claimedOrderCount)),
		"releasedExecutionLogCount", utils.FormatInt(releasedExecutionLogCount),
		"nextCursor", utils.FormatUint(nextCursor),
	)
}

func emitOrderClaimed(
	prevAddr address,
	prevRealm string,
	order *pdca.Order,
	group *pdca.Group,
	claimedAmount int64,
	status pdca.OrderStatus,
) {
	chain.Emit(
		"DCAOrderClaimed",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"owner", order.Owner().String(),
		"groupId", order.GroupID(),
		"outputToken", group.OutputToken(),
		"claimedAmount", utils.FormatInt(claimedAmount),
		"totalClaimedAmount", order.ClaimedAmount().ToString(),
		"debtX128", order.DebtX128().ToString(),
		"status", status.String(),
	)
}

func emitOrderCancelled(
	prevAddr address,
	prevRealm string,
	order *pdca.Order,
	group *pdca.Group,
	claimedAmount int64,
	refundedAmount int64,
) {
	chain.Emit(
		"DCAOrderCancelled",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"owner", order.Owner().String(),
		"groupId", order.GroupID(),
		"inputToken", group.InputToken(),
		"outputToken", group.OutputToken(),
		"refundedAmount", utils.FormatInt(refundedAmount),
		"claimedAmount", utils.FormatInt(claimedAmount),
		"totalClaimedAmount", order.ClaimedAmount().ToString(),
		"debtX128", order.DebtX128().ToString(),
		"status", pdca.OrderStatusCancelled.String(),
		"cancelRound", utils.FormatUint(group.Round()),
		"groupOrderAmount", utils.FormatInt(group.OrderAmount()),
	)
}

func emitExecutionFeeCollected(
	prevAddr address,
	prevRealm string,
	group *pdca.Group,
	executionFeeAmount int64,
	forwardedAmount int64,
	pendingAmount int64,
) {
	chain.Emit(
		"DCAExecutionFeeCollected",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"groupId", group.ID(),
		"tokenPath", group.OutputToken(),
		"round", utils.FormatUint(group.Round()),
		"executionFeeAmount", utils.FormatInt(executionFeeAmount),
		"forwardedAmount", utils.FormatInt(forwardedAmount),
		"pendingAmount", utils.FormatInt(pendingAmount),
	)
}

func emitExecutionFeeRateChanged(prevAddr address, prevRealm string, previousExecutionFeeRate int64, executionFeeRate int64) {
	chain.Emit(
		"DCAExecutionFeeRateChanged",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"previousExecutionFeeRate", utils.FormatInt(previousExecutionFeeRate),
		"executionFeeRate", utils.FormatInt(executionFeeRate),
	)
}

func emitSlotStepChanged(prevAddr address, prevRealm string, interval int64, previousSlotStep int64, slotStep int64) {
	chain.Emit(
		"DCASlotStepChanged",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"interval", utils.FormatInt(interval),
		"previousSlotStep", utils.FormatInt(previousSlotStep),
		"slotStep", utils.FormatInt(slotStep),
	)
}

func emitExecutionLogsReleased(prevAddr address, prevRealm string, order *pdca.Order, group *pdca.Group, releasedExecutionLogCount int64) {
	chain.Emit(
		"DCAExecutionLogsReleased",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"groupId", group.ID(),
		"round", utils.FormatUint(group.Round()),
		"releasedExecutionLogCount", utils.FormatInt(releasedExecutionLogCount),
		"remainingExecutionLogCount", utils.FormatInt(order.ExecutionLogCount()),
	)
}

func emitConfigUpdated(prevAddr address, prevRealm string, key string, previousValue int64, value int64) {
	chain.Emit(
		"DCAConfigUpdated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"key", key,
		"previousValue", utils.FormatInt(previousValue),
		"value", utils.FormatInt(value),
	)
}

func emitAllowedIntervalUpdated(prevAddr address, prevRealm string, interval int64, allowed bool) {
	chain.Emit(
		"DCAAllowedIntervalUpdated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"interval", utils.FormatInt(interval),
		"allowed", utils.FormatBool(allowed),
	)
}

func emitWhitelistedPoolUpdated(prevAddr address, prevRealm string, poolPath string, whitelisted bool) {
	chain.Emit(
		"DCAWhitelistedPoolUpdated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"poolPath", poolPath,
		"whitelisted", utils.FormatBool(whitelisted),
	)
}

// emitOrderForceCancelled reports an order closed by a keeper with ForceCancelOrder.
// It carries the same fields as DCAOrderCancelled; the order's status is
// cancelled, and its output and refund went to the owner.
func emitOrderForceCancelled(
	prevAddr address,
	prevRealm string,
	order *pdca.Order,
	group *pdca.Group,
	claimedAmount int64,
	refundedAmount int64,
) {
	chain.Emit(
		"DCAOrderForceCancelled",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"owner", order.Owner().String(),
		"groupId", order.GroupID(),
		"inputToken", group.InputToken(),
		"outputToken", group.OutputToken(),
		"refundedAmount", utils.FormatInt(refundedAmount),
		"claimedAmount", utils.FormatInt(claimedAmount),
		"totalClaimedAmount", order.ClaimedAmount().ToString(),
		"debtX128", order.DebtX128().ToString(),
		"status", pdca.OrderStatusCancelled.String(),
		"cancelRound", utils.FormatUint(group.Round()),
		"groupOrderAmount", utils.FormatInt(group.OrderAmount()),
	)
}

func emitTokenMinAmountPerExecutionUpdated(
	prevAddr address,
	prevRealm string,
	tokenPath string,
	previousMinAmountPerExecution int64,
	minAmountPerExecution int64,
) {
	chain.Emit(
		"DCATokenMinAmountPerExecutionUpdated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"tokenPath", tokenPath,
		"prevMinAmountPerExecution", utils.FormatInt(previousMinAmountPerExecution),
		"minAmountPerExecution", utils.FormatInt(minAmountPerExecution),
	)
}

// emitPairPriceLimitUpdated reports a pair price limit change;
// minOutputPerInputX128 "0" and updatedAt 0 mean the limit was removed.
func emitPairPriceLimitUpdated(
	prevAddr address,
	prevRealm string,
	inputToken string,
	outputToken string,
	previousMinOutputPerInputX128 string,
	minOutputPerInputX128 string,
	updatedAt int64,
) {
	chain.Emit(
		"DCAPairPriceLimitUpdated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"inputToken", inputToken,
		"outputToken", outputToken,
		"prevMinOutputPerInputX128", previousMinOutputPerInputX128,
		"minOutputPerInputX128", minOutputPerInputX128,
		"updatedAt", utils.FormatInt(updatedAt),
	)
}
