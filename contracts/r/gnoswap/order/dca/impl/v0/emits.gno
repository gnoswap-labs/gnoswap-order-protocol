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

func emitOrderCreated(prevAddr address, prevRealm string, order *pdca.Order, group *pdca.Group, depositAmount int64) {
	// The deposit is the order input plus the prepaid creation fee.
	creationFeeAmount := depositAmount - order.AmountPerExecution()*order.ExecutionCount()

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
		"creationFeeAmount", utils.FormatInt(creationFeeAmount),
		"startRound", utils.FormatUint(order.StartRound()),
		"endRound", utils.FormatUint(order.EndRound()),
		"debtX128", order.DebtX128().ToString(),
		"executionLogCount", utils.FormatInt(order.ExecutionLogCount()),
		"groupOrderAmount", utils.FormatInt(group.OrderAmount()),
		"groupNextExecutionTimestamp", utils.FormatInt(group.NextExecutionTimestamp()),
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
		"executionFeeAmount", utils.FormatInt(result.executionFeeAmount),
		"swapAmountIn", utils.FormatInt(result.swapAmountIn),
		"swapAmountOut", utils.FormatInt(result.swapAmountOut),
		"protocolFeeAmount", utils.FormatInt(result.protocolFeeAmount),
		"executedAmountOut", utils.FormatInt(result.executedAmountOut),
		"executionFeeRate", utils.FormatInt(result.executionFeeRate),
		"protocolFeeRate", utils.FormatInt(result.protocolFeeRate),
		"accumulatedOutputPerAmountX128", group.AccumulatedOutputPerAmountX128().ToString(),
		"endedOrderAmount", utils.FormatInt(result.endedOrderAmount),
		"nextOrderAmount", utils.FormatInt(group.OrderAmount()),
		"scheduledTimestamp", utils.FormatInt(result.scheduledTimestamp),
		"executionTimestamp", utils.FormatInt(group.LastExecutionTimestamp()),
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

func emitCreationFeeWithdrawn(
	prevAddr address,
	prevRealm string,
	tokenPath string,
	recipient address,
	amount int64,
	remainingAmount int64,
) {
	chain.Emit(
		"DCACreationFeeWithdrawn",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"tokenPath", tokenPath,
		"recipient", recipient.String(),
		"amount", utils.FormatInt(amount),
		"remainingAmount", utils.FormatInt(remainingAmount),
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
