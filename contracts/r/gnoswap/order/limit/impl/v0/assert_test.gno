package impl

import (
	"chain"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"
)

func TestLimitMutatorsRejectAttachedNativeCoinsBeforeChangingState(cur realm, t *testing.T) {
	unitPrepare(cur)
	id := unitCreate(cur, unitAlice, 1000, 100, time.Now().Unix()+3600)

	originalSend := testing.GetContext().OriginSend
	defer testing.SetOriginSend(originalSend)

	config := lo.GetConfig()

	entries := []struct {
		name   string
		caller address
		call   func(cur realm)
	}{
		{name: "create", caller: unitAlice, call: func(cur realm) {
			lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 1000, 100, 0, time.Now().Unix()+3600)
		}},
		{name: "execute", caller: unitKeeper, call: func(cur realm) { lo.ExecuteOrder(cross(cur), id, 400, unitRoute, "100") }},
		{name: "cancel", caller: unitAlice, call: func(cur realm) { lo.CancelOrder(cross(cur), id) }},
		{name: "cleanup", caller: unitBob, call: func(cur realm) { lo.CleanupExpiredOrders(cross(cur), 0, 10) }},
		{name: "execution fee", caller: unitAdmin, call: func(cur realm) { lo.SetExecutionFeeRate(cross(cur), 37) }},
		{name: "minimum making", caller: unitAdmin, call: func(cur realm) { lo.SetMinMakingAmount(cross(cur), 999) }},
		{name: "dust", caller: unitAdmin, call: func(cur realm) { lo.SetDustThreshold(cross(cur), 999) }},
		{name: "deadlines", caller: unitAdmin, call: func(cur realm) { lo.SetOrderDeadlines(cross(cur), 1, 999) }},
		{name: "cleanup batch", caller: unitAdmin, call: func(cur realm) { lo.SetMaxCleanupBatchSize(cross(cur), 9) }},
	}
	for _, entry := range entries {
		t.Run(entry.name, func(cur realm, t *testing.T) {
			before := unitReadSettlement(id, unitAlice)

			testing.SetRealm(testing.NewUserRealm(entry.caller))
			testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
			uassert.AbortsContains(t, cur, "GNOSWAP-COMMON-002", func() { entry.call(cur) })
			testing.SetOriginSend(nil)
			unitAssertSettlementUnchanged(t, before, id, unitAlice)
			unitAssertLimitConfig(t, lo.GetConfig(), config.ExecutionFeeRate(), config.MinMakingAmount(), config.DustThreshold(), config.MinOrderDuration(), config.MaxOrderDuration(), config.MaxCleanupBatchSize())
		})
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(1000), lo.CancelOrder(cross(cur), id))
}

// DCA covers guard precedence at entry points; Limit previously covered only
// successful fills under withdrawal halts in a standalone filetest.
func TestLimitHaltPrecedesAuthorizationAndInvalidArguments(cur realm, t *testing.T) {
	entries := []struct {
		name      string
		operation string
		call      func(cur realm)
	}{
		{name: "create before invalid terms", operation: halt.OperationExecute, call: func(cur realm) {
			lo.CreateOrder(cross(cur), "", "", 0, 0, 0, 0)
		}},
		{name: "execute before keeper and lookup", operation: halt.OperationExecute, call: func(cur realm) {
			lo.ExecuteOrder(cross(cur), ^uint64(0), -1, "", "")
		}},
		{name: "cancel before lookup and ownership", operation: halt.OperationWithdraw, call: func(cur realm) {
			lo.CancelOrder(cross(cur), ^uint64(0))
		}},
		{name: "cleanup before empty batch shortcut", operation: halt.OperationWithdraw, call: func(cur realm) {
			lo.CleanupExpiredOrders(cross(cur), 0, 0)
		}},
	}

	for _, target := range []string{halt.TargetLimit, halt.TargetAll} {
		for _, entry := range entries {
			t.Run(target+" / "+entry.name, func(cur realm, t *testing.T) {
				wasHalted := halt.IsHalted(target, entry.operation)

				unitSetOrderHalt(cur, target, entry.operation, true)
				defer unitSetOrderHalt(cur, target, entry.operation, wasHalted)

				orders, owners := lo.GetOrders().Size(), lo.GetOrdersByOwner().Size()

				testing.SetRealm(testing.NewUserRealm(unitBob))
				uassert.AbortsContains(t, cur, errHalted, func() { entry.call(cur) })
				uassert.Equal(t, orders, lo.GetOrders().Size())
				uassert.Equal(t, owners, lo.GetOrdersByOwner().Size())
			})
		}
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
