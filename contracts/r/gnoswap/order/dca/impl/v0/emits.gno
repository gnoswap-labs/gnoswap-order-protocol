package impl

import (
	"chain"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	"gno.land/p/gnoswap/utils/v1"
)

// Events carry the accumulator state (accX128, round, rate),
// so indexers can compute claimable amounts without querying state:
//
//	amountPerExecution * (acc(min(round, endRound)) - accDebtX128) / 2^128

func emitGroupCreated(prevAddr address, prevRealm string, group *pdca.Group) {
	chain.Emit(
		"DCAGroupCreated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"groupId", group.ID(),
		"tokenIn", group.TokenIn(),
		"tokenOut", group.TokenOut(),
		"interval", utils.FormatInt(group.Interval()),
		"nextExecutionAt", utils.FormatInt(group.NextExecutionAt()),
	)
}

func emitOrderCreated(prevAddr address, prevRealm string, order *pdca.Order, group *pdca.Group, depositAmount int64) {
	chain.Emit(
		"DCAOrderCreated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"owner", order.Owner().String(),
		"groupId", order.GroupID(),
		"tokenIn", group.TokenIn(),
		"tokenOut", group.TokenOut(),
		"interval", utils.FormatInt(group.Interval()),
		"amountPerExecution", utils.FormatInt(order.AmountPerExecution()),
		"totalExecutions", utils.FormatInt(order.TotalExecutions()),
		"depositAmount", utils.FormatInt(depositAmount),
		"feeAmount", utils.FormatInt(order.FeePaid()),
		"startRound", utils.FormatUint(order.StartRound()),
		"endRound", utils.FormatUint(order.EndRound()),
		"accDebtX128", order.AccDebtX128().ToString(),
		"groupRate", utils.FormatInt(group.Rate()),
		"groupNextExecutionAt", utils.FormatInt(group.NextExecutionAt()),
	)
}

func emitGroupExecuted(prevAddr address, prevRealm string, group *pdca.Group, result roundResult) {
	chain.Emit(
		"DCAGroupExecuted",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"groupId", group.ID(),
		"poolPath", group.LastPoolPath(),
		"tokenIn", group.TokenIn(),
		"tokenOut", group.TokenOut(),
		"round", utils.FormatUint(group.Round()),
		"amountIn", utils.FormatInt(result.amountIn),
		"executionFee", utils.FormatInt(result.executionFee),
		"amountOut", utils.FormatInt(result.amountOut),
		"accX128", group.AccX128().ToString(),
		"endedRate", utils.FormatInt(result.endedRate),
		"nextRate", utils.FormatInt(group.Rate()),
		"scheduledAt", utils.FormatInt(result.scheduledAt),
		"executedAt", utils.FormatInt(group.LastExecutedAt()),
		"nextExecutionAt", utils.FormatInt(group.NextExecutionAt()),
	)
}

func emitGroupSettled(prevAddr address, prevRealm string, groupID string, examined int, settled int, nextCursor uint64) {
	chain.Emit(
		"DCAGroupSettled",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"groupId", groupID,
		"examined", utils.FormatInt(int64(examined)),
		"settled", utils.FormatInt(int64(settled)),
		"nextCursor", utils.FormatUint(nextCursor),
	)
}

func emitOrderClaimed(prevAddr address, prevRealm string, order *pdca.Order, group *pdca.Group, amount int64) {
	chain.Emit(
		"DCAOrderClaimed",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"owner", order.Owner().String(),
		"groupId", order.GroupID(),
		"tokenOut", group.TokenOut(),
		"amount", utils.FormatInt(amount),
		"claimedOut", order.ClaimedOut().ToString(),
		"accDebtX128", order.AccDebtX128().ToString(),
		"status", order.Status().String(),
	)
}

func emitOrderCancelled(prevAddr address, prevRealm string, order *pdca.Order, group *pdca.Group, claimed int64) {
	chain.Emit(
		"DCAOrderCancelled",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"orderId", utils.FormatUint(order.ID()),
		"owner", order.Owner().String(),
		"groupId", order.GroupID(),
		"tokenIn", group.TokenIn(),
		"tokenOut", group.TokenOut(),
		"refundIn", utils.FormatInt(order.RefundedIn()),
		"claimedAmount", utils.FormatInt(claimed),
		"claimedOut", order.ClaimedOut().ToString(),
		"accDebtX128", order.AccDebtX128().ToString(),
		"status", order.Status().String(),
		"groupRate", utils.FormatInt(group.Rate()),
	)
}

func emitConfigUpdated(prevAddr address, prevRealm string, key string, prevValue int64, newValue int64) {
	chain.Emit(
		"DCAConfigUpdated",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"key", key,
		"prevValue", utils.FormatInt(prevValue),
		"newValue", utils.FormatInt(newValue),
	)
}

func emitFeeWithdrawn(prevAddr address, prevRealm string, tokenPath string, recipient address, amount int64, remaining int64) {
	chain.Emit(
		"DCAFeeWithdrawn",
		"prevAddr", prevAddr.String(),
		"prevRealm", prevRealm,
		"tokenPath", tokenPath,
		"recipient", recipient.String(),
		"amount", utils.FormatInt(amount),
		"remaining", utils.FormatInt(remaining),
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
