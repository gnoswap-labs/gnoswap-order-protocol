package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

type unitHaltTransitionSwitches struct {
	dcaExecute, dcaWithdraw     bool
	limitExecute, limitWithdraw bool
	allExecute, allWithdraw     bool
}

func unitHaltTransitionClearSwitches(cur realm) unitHaltTransitionSwitches {
	allExecute := halt.IsHalted(halt.TargetAll, halt.OperationExecute)
	allWithdraw := halt.IsHalted(halt.TargetAll, halt.OperationWithdraw)
	unitSetOrderHalt(cur, halt.TargetAll, halt.OperationExecute, false)
	unitSetOrderHalt(cur, halt.TargetAll, halt.OperationWithdraw, false)
	previous := unitHaltTransitionSwitches{
		dcaExecute:    halt.IsHalted(halt.TargetDCA, halt.OperationExecute),
		dcaWithdraw:   halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw),
		limitExecute:  halt.IsHalted(halt.TargetLimit, halt.OperationExecute),
		limitWithdraw: halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw),
		allExecute:    allExecute,
		allWithdraw:   allWithdraw,
	}
	unitSetOrderHalt(cur, halt.TargetDCA, halt.OperationExecute, false)
	unitSetOrderHalt(cur, halt.TargetDCA, halt.OperationWithdraw, false)
	unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationExecute, false)
	unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationWithdraw, false)
	unitSetOrderHalt(cur, halt.TargetAll, halt.OperationExecute, false)
	unitSetOrderHalt(cur, halt.TargetAll, halt.OperationWithdraw, false)

	return previous
}

func unitHaltTransitionRestoreSwitches(cur realm, switches unitHaltTransitionSwitches) {
	unitSetOrderHalt(cur, halt.TargetDCA, halt.OperationExecute, switches.dcaExecute)
	unitSetOrderHalt(cur, halt.TargetDCA, halt.OperationWithdraw, switches.dcaWithdraw)
	unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationExecute, switches.limitExecute)
	unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationWithdraw, switches.limitWithdraw)
	unitSetOrderHalt(cur, halt.TargetAll, halt.OperationExecute, switches.allExecute)
	unitSetOrderHalt(cur, halt.TargetAll, halt.OperationWithdraw, switches.allWithdraw)
}

func TestHaltTransitionResumesPartiallyFilledPendingFeeOrder(cur realm, t *testing.T) {
	for _, target := range []string{halt.TargetLimit, halt.TargetAll} {
		t.Run(target, func(cur realm, t *testing.T) {
			unitPrepare(cur)

			previousConfig := lo.GetConfig()
			defer unitRestoreConfig(cur, previousConfig)

			previousHalts := unitHaltTransitionClearSwitches(cur)
			defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

			previousProtocolFeeHalt := feeSettlementIsProtocolFeeHalted()
			defer feeSettlementSetProtocolFeeHalt(cur, previousProtocolFeeHalt)

			feeSettlementSetProtocolFeeHalt(cur, false)

			const (
				feeRate   int64 = 1_000
				firstFill int64 = 400
			)

			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetExecutionFeeRate(cross(cur), feeRate)
			lo.SetDustThreshold(cross(cur), 0)
			orderID := unitCreate(cur, unitAlice, 1_000, 1, time.Now().Unix()+3600)
			pendingBeforeFill := lo.GetPendingExecutionFeeAmount(unitBarPath)

			ownerOutputBeforeFirstFill := bar.BalanceOf(unitAlice)

			feeSettlementSetProtocolFeeHalt(cur, true)
			actualInput, firstOutput := unitExecute(cur, orderID, firstFill)
			uassert.Equal(t, firstFill, actualInput)
			uassert.True(t, firstOutput > 0, "the first partial fill returns output")
			firstFee := firstOutput * feeRate / plimit.BpsDenominator
			uassert.Equal(t, firstOutput-firstFee, bar.BalanceOf(unitAlice)-ownerOutputBeforeFirstFill)

			order := lo.GetOrder(orderID)
			uassert.True(t, order != nil, "the partially filled order remains active")
			filledBeforeReject := order.FilledInput()
			refundedBeforeReject := order.RefundedInput()
			remainingBeforeReject := order.RemainingInput()
			grossBeforeReject := order.GrossOutput()
			feeBeforeReject := order.ExecutionFee()

			uassert.Equal(t, firstFill, filledBeforeReject)
			uassert.Equal(t, int64(0), refundedBeforeReject)
			uassert.Equal(t, int64(600), remainingBeforeReject)
			uassert.True(t, feeBeforeReject > 0, "the partial fill accrues an execution fee")
			uassert.Equal(t, pendingBeforeFill+feeBeforeReject, lo.GetPendingExecutionFeeAmount(unitBarPath))

			beforeReject := unitReadSettlement(orderID, unitAlice)

			unitSetOrderHalt(cur, target, halt.OperationExecute, true)
			testing.SetRealm(testing.NewUserRealm(unitKeeper))
			uassert.AbortsContains(t, cur, errHalted, func() {
				lo.ExecuteOrder(cross(cur), orderID, remainingBeforeReject, unitRoute, "100")
			})
			unitAssertSettlementUnchanged(t, beforeReject, orderID, unitAlice)

			unitSetOrderHalt(cur, target, halt.OperationExecute, false)
			feeSettlementSetProtocolFeeHalt(cur, false)
			unitPrepare(cur)

			pendingToFlush := lo.GetPendingExecutionFeeAmount(unitBarPath)
			protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
			protocolFeeBefore := bar.BalanceOf(protocolFeeAddress)
			proxyOutputBefore := bar.BalanceOf(lo.Address())
			ownerOutputBefore := bar.BalanceOf(unitAlice)

			actualInput, resumedOutput := unitExecute(cur, orderID, remainingBeforeReject)
			uassert.Equal(t, remainingBeforeReject, actualInput)
			uassert.True(t, resumedOutput > 0, "resuming execution fills the remaining input")
			cumulativeFee := (grossBeforeReject + resumedOutput) * feeRate / plimit.BpsDenominator
			incrementalFee := cumulativeFee - feeBeforeReject
			uassert.Equal(t, resumedOutput-incrementalFee, bar.BalanceOf(unitAlice)-ownerOutputBefore)
			uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= pendingToFlush, "resuming the fill forwards pending fees")
			uassert.Equal(t, -pendingToFlush, bar.BalanceOf(lo.Address())-proxyOutputBefore)
			uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
			uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), access.MustGetAddress(prbac.ROLE_ROUTER.String())))
			uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))
			uassert.True(t, lo.GetOrder(orderID) == nil, "the resumed fill removes the completed order")
			uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "completion removes the owner index")

			testing.SetRealm(testing.NewUserRealm(unitKeeper))
			uassert.AbortsContains(t, cur, errOrderNotFound, func() {
				lo.ExecuteOrder(cross(cur), orderID, 1, unitRoute, "100")
			})
		})
	}
}

func TestHaltTransitionWithdrawsFundedOrdersAfterResume(cur realm, t *testing.T) {
	for _, target := range []string{halt.TargetLimit, halt.TargetAll} {
		t.Run(target, func(cur realm, t *testing.T) {
			t.Run("cancel partially filled order", func(cur realm, t *testing.T) {
				unitPrepare(cur)

				previousConfig := lo.GetConfig()
				defer unitRestoreConfig(cur, previousConfig)

				previousHalts := unitHaltTransitionClearSwitches(cur)
				defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

				previousProtocolFeeHalt := feeSettlementIsProtocolFeeHalted()
				defer feeSettlementSetProtocolFeeHalt(cur, previousProtocolFeeHalt)

				feeSettlementSetProtocolFeeHalt(cur, false)

				testing.SetRealm(testing.NewUserRealm(unitAdmin))
				lo.SetExecutionFeeRate(cross(cur), 0)
				lo.SetDustThreshold(cross(cur), 0)
				orderID := unitCreate(cur, unitAlice, 600, 1, time.Now().Unix()+3600)
				actualInput, output := unitExecute(cur, orderID, 200)
				uassert.Equal(t, int64(200), actualInput)
				uassert.True(t, output > 0, "the order has a real partial fill before cancellation")

				order := lo.GetOrder(orderID)
				uassert.True(t, order != nil, "the partially filled order remains active")
				remainingBeforeReject := order.RemainingInput()
				uassert.Equal(t, int64(400), remainingBeforeReject)

				beforeReject := unitReadSettlement(orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, true)
				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.AbortsContains(t, cur, errHalted, func() {
					lo.CancelOrder(cross(cur), orderID)
				})
				unitAssertSettlementUnchanged(t, beforeReject, orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, false)

				ownerInputBeforeRefund := foo.BalanceOf(unitAlice)
				proxyInputBeforeRefund := foo.BalanceOf(lo.Address())

				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.Equal(t, remainingBeforeReject, lo.CancelOrder(cross(cur), orderID))
				uassert.Equal(t, remainingBeforeReject, foo.BalanceOf(unitAlice)-ownerInputBeforeRefund)
				uassert.Equal(t, -remainingBeforeReject, foo.BalanceOf(lo.Address())-proxyInputBeforeRefund)
				uassert.True(t, lo.GetOrder(orderID) == nil, "resumed cancellation removes the order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "resumed cancellation removes the owner index")
			})

			t.Run("expired cleanup refunds after resume", func(cur realm, t *testing.T) {
				unitPrepare(cur)

				previousConfig := lo.GetConfig()
				defer unitRestoreConfig(cur, previousConfig)

				previousHalts := unitHaltTransitionClearSwitches(cur)
				defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

				testing.SetRealm(testing.NewUserRealm(unitAdmin))
				lo.SetOrderDeadlines(cross(cur), 1, previousConfig.MaxOrderDuration())
				lo.SetMaxCleanupBatchSize(cross(cur), 1)

				making := int64(700)
				expiresAt := time.Now().Unix() + 10
				ownerInputBeforeCreate := foo.BalanceOf(unitAlice)
				proxyInputBeforeCreate := foo.BalanceOf(lo.Address())
				orderID := unitCreate(cur, unitAlice, making, 1, expiresAt)

				testing.SkipHeights(3)

				if now := time.Now().Unix(); now <= expiresAt {
					testing.SkipHeights((expiresAt-now)/5 + 1)
				}

				order := lo.GetOrder(orderID)
				uassert.True(t, order != nil, "the expired order remains funded until cleanup")
				uassert.True(t, order.Status(time.Now().Unix()) == plimit.OrderStatusExpired, "the order has reached its expiry")
				uassert.Equal(t, int64(0), order.FilledInput())

				beforeReject := unitReadSettlement(orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, true)
				testing.SetRealm(testing.NewUserRealm(unitBob))
				uassert.AbortsContains(t, cur, errHalted, func() {
					lo.CleanupExpiredOrders(cross(cur), orderID-1, 1)
				})
				unitAssertSettlementUnchanged(t, beforeReject, orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, false)
				testing.SetRealm(testing.NewUserRealm(unitBob))

				expired, cursor := lo.CleanupExpiredOrders(cross(cur), orderID-1, 1)
				uassert.Equal(t, 1, expired)
				uassert.Equal(t, uint64(0), cursor)
				uassert.Equal(t, making, foo.BalanceOf(unitAlice)-ownerInputBeforeCreate)
				uassert.Equal(t, proxyInputBeforeCreate, foo.BalanceOf(lo.Address()))
				uassert.True(t, lo.GetOrder(orderID) == nil, "resumed cleanup removes the expired order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "resumed cleanup removes the owner index")
			})
		})
	}
}

func TestDCAOnlyHaltsDoNotBlockLimitOrderTransitions(cur realm, t *testing.T) {
	for _, operation := range []string{halt.OperationExecute, halt.OperationWithdraw} {
		t.Run(operation, func(cur realm, t *testing.T) {
			unitPrepare(cur)

			previousConfig := lo.GetConfig()
			defer unitRestoreConfig(cur, previousConfig)

			previousHalts := unitHaltTransitionClearSwitches(cur)
			defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

			previousProtocolFeeHalt := feeSettlementIsProtocolFeeHalted()
			defer feeSettlementSetProtocolFeeHalt(cur, previousProtocolFeeHalt)

			feeSettlementSetProtocolFeeHalt(cur, false)
			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetExecutionFeeRate(cross(cur), 0)
			lo.SetDustThreshold(cross(cur), 0)

			unitSetOrderHalt(cur, halt.TargetDCA, operation, true)
			uassert.True(t, halt.IsHalted(halt.TargetDCA, operation), "the DCA switch is on")
			uassert.True(t, !halt.IsHalted(halt.TargetLimit, operation), "the DCA switch does not halt Limit")

			orderID := unitCreate(cur, unitAlice, 300, 1, time.Now().Unix()+3600)

			if operation == halt.OperationExecute {
				actualInput, output := unitExecute(cur, orderID, 100)
				uassert.Equal(t, int64(100), actualInput)
				uassert.True(t, output > 0, "Limit execution proceeds under a DCA-only execution halt")
				uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
				order := lo.GetOrder(orderID)
				uassert.True(t, order != nil, "the partially executed order remains active")
				uassert.Equal(t, int64(100), order.FilledInput())
				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.Equal(t, int64(200), lo.CancelOrder(cross(cur), orderID))
			} else {
				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.Equal(t, int64(300), lo.CancelOrder(cross(cur), orderID))
			}

			uassert.True(t, lo.GetOrder(orderID) == nil, "the Limit order can be withdrawn under a DCA-only halt")
			uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "the successful Limit transition removes its owner index")
		})
	}
}

func TestLimitAndAllHaltsRemainEffectiveUntilBothResume(cur realm, t *testing.T) {
	for _, operation := range []string{halt.OperationExecute, halt.OperationWithdraw} {
		t.Run(operation, func(cur realm, t *testing.T) {
			unitPrepare(cur)

			previousConfig := lo.GetConfig()
			defer unitRestoreConfig(cur, previousConfig)

			previousHalts := unitHaltTransitionClearSwitches(cur)
			defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

			previousProtocolFeeHalt := feeSettlementIsProtocolFeeHalted()
			defer feeSettlementSetProtocolFeeHalt(cur, previousProtocolFeeHalt)

			feeSettlementSetProtocolFeeHalt(cur, false)
			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetExecutionFeeRate(cross(cur), 0)
			lo.SetDustThreshold(cross(cur), 0)
			orderID := unitCreate(cur, unitAlice, 300, 1, time.Now().Unix()+3600)

			unitSetOrderHalt(cur, halt.TargetLimit, operation, true)
			unitSetOrderHalt(cur, halt.TargetAll, operation, true)

			beforeReject := unitReadSettlement(orderID, unitAlice)
			remainingBeforeReject := beforeReject.order.RemainingInput()
			unitHaltTransitionAssertOperationBlocked(cur, t, operation, orderID, remainingBeforeReject)
			unitAssertSettlementUnchanged(t, beforeReject, orderID, unitAlice)

			unitSetOrderHalt(cur, halt.TargetLimit, operation, false)
			uassert.True(t, halt.IsHalted(halt.TargetLimit, operation), "the remaining all-target switch still halts Limit")
			unitHaltTransitionAssertOperationBlocked(cur, t, operation, orderID, remainingBeforeReject)
			unitAssertSettlementUnchanged(t, beforeReject, orderID, unitAlice)

			unitSetOrderHalt(cur, halt.TargetAll, operation, false)

			if operation == halt.OperationExecute {
				actualInput, output := unitExecute(cur, orderID, remainingBeforeReject)
				uassert.Equal(t, remainingBeforeReject, actualInput)
				uassert.True(t, output > 0, "execution resumes after both switches are off")
				uassert.True(t, lo.GetOrder(orderID) == nil, "the resumed execution removes the completed order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "the resumed execution removes its owner index")
				uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
			} else {
				ownerInputBeforeRefund := foo.BalanceOf(unitAlice)
				proxyInputBeforeRefund := foo.BalanceOf(lo.Address())

				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.Equal(t, int64(300), lo.CancelOrder(cross(cur), orderID))
				uassert.Equal(t, int64(300), foo.BalanceOf(unitAlice)-ownerInputBeforeRefund)
				uassert.Equal(t, int64(-300), foo.BalanceOf(lo.Address())-proxyInputBeforeRefund)
				uassert.True(t, lo.GetOrder(orderID) == nil, "withdrawal resumes after both switches are off")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "the resumed withdrawal removes its owner index")
			}
		})
	}
}

func unitHaltTransitionAssertOperationBlocked(cur realm, t *testing.T, operation string, orderID uint64, amount int64) {
	if operation == halt.OperationExecute {
		testing.SetRealm(testing.NewUserRealm(unitKeeper))
		uassert.AbortsContains(t, cur, errHalted, func() {
			lo.ExecuteOrder(cross(cur), orderID, amount, unitRoute, "100")
		})

		return
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.AbortsContains(t, cur, errHalted, func() {
		lo.CancelOrder(cross(cur), orderID)
	})
}
