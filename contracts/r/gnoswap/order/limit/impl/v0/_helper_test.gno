package impl

import (
	"testing"
	"time"

	manager "gno.land/p/gnoswap/order/access/manager/v0"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"

	"gno.land/r/gnoswap/access/v1"
	protocolhalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

type unitAdmissionBalances struct {
	ownerInput  int64
	ownerOutput int64
	proxyInput  int64
	proxyOutput int64
	allowance   int64
}

func unitReadAdmissionBalances(owner address) unitAdmissionBalances {
	return unitAdmissionBalances{
		ownerInput:  foo.BalanceOf(owner),
		ownerOutput: bar.BalanceOf(owner),
		proxyInput:  foo.BalanceOf(lo.Address()),
		proxyOutput: bar.BalanceOf(lo.Address()),
		allowance:   foo.Allowance(owner, lo.Address()),
	}
}

func unitAssertAdmissionBalancesUnchanged(t *testing.T, before unitAdmissionBalances, owner address) {
	t.Helper()

	after := unitReadAdmissionBalances(owner)
	uassert.Equal(t, before.ownerInput, after.ownerInput)
	uassert.Equal(t, before.ownerOutput, after.ownerOutput)
	uassert.Equal(t, before.proxyInput, after.proxyInput)
	uassert.Equal(t, before.proxyOutput, after.proxyOutput)
	uassert.Equal(t, before.allowance, after.allowance)
}

func unitFundAndApproveAdmission(cur realm, owner address) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Transfer(cross(cur), owner, 1_000)
	testing.SetRealm(testing.NewUserRealm(owner))
	foo.Approve(cross(cur), lo.Address(), unitMaxApprove)
}

func unitRestoreKeeperPolicy(cur realm, role manager.RoleId, closed bool) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, role)
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, closed)
}

func unitRevokeDCARole(cur realm) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, unitBob)
}

func unitRestoreKeeperTransitionPolicy(cur realm, originalRole manager.RoleId, originalClosed bool, account address, originalMembershipSince int64) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, originalRole)
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, originalClosed)

	if originalMembershipSince == 0 {
		keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, account)
	} else if keeper.GetRoleMemberSince(keeper.DCAKeeperRole, account) == 0 {
		keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, account)
	}
}

func unitCancelTransitionOrder(cur realm, orderID uint64) {
	if lo.GetOrder(orderID) == nil {
		return
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	lo.CancelOrder(cross(cur), orderID)
}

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

func unitHaltTransitionAssertOperationBlocked(cur realm, t *testing.T, operation string, orderID uint64, amount int64) {
	t.Helper()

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

func feeSettlementIsProtocolFeeHalted() bool {
	return protocolhalt.IsHaltedProtocolFee()
}

func feeSettlementSetProtocolFeeHalt(cur realm, halted bool) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypeProtocolFee, halted)
}

func unitAssertLimitConfig(t *testing.T, config *plimit.Config, feeRate, minMaking, dust, minDuration, maxDuration, cleanupBatch int64) {
	t.Helper()
	uassert.Equal(t, feeRate, config.ExecutionFeeRate())
	uassert.Equal(t, minMaking, config.MinMakingAmount())
	uassert.Equal(t, dust, config.DustThreshold())
	uassert.Equal(t, minDuration, config.MinOrderDuration())
	uassert.Equal(t, maxDuration, config.MaxOrderDuration())
	uassert.Equal(t, cleanupBatch, config.MaxCleanupBatchSize())
}

// Target-local switch state is read with the global switch temporarily off so
// restoration does not turn an inherited global halt into a local halt.
func unitReadOrderHaltSwitch(cur realm, target, operation string) (bool, bool) {
	globalHalted := halt.IsHalted(halt.TargetAll, operation)
	if target == halt.TargetAll {
		return globalHalted, globalHalted
	}

	if globalHalted {
		unitSetOrderHalt(cur, halt.TargetAll, operation, false)
	}

	targetHalted := halt.IsHalted(target, operation)

	return targetHalted, globalHalted
}

func unitRestoreOrderHaltSwitches(cur realm, target, operation string, targetHalted, globalHalted bool) {
	unitSetOrderHalt(cur, target, operation, targetHalted)

	if target != halt.TargetAll {
		unitSetOrderHalt(cur, halt.TargetAll, operation, globalHalted)
	}
}

func unitSetOrderHalt(cur realm, target, operation string, halted bool) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	halt.SetHalted(cross(cur), target, operation, halted)
}

type unitSettlementSnapshot struct {
	order                                     *plimit.Order
	ownerInput, ownerOutput                   int64
	escrowInput, escrowOutput                 int64
	pendingFee, routerAllowance, feeAllowance int64
	orders, owners                            int
}

func unitReadSettlement(orderID uint64, owner address) unitSettlementSnapshot {
	return unitSettlementSnapshot{
		order:           lo.GetOrder(orderID),
		ownerInput:      foo.BalanceOf(owner),
		ownerOutput:     bar.BalanceOf(owner),
		escrowInput:     foo.BalanceOf(lo.Address()),
		escrowOutput:    bar.BalanceOf(lo.Address()),
		pendingFee:      lo.GetPendingExecutionFeeAmount(unitBarPath),
		routerAllowance: foo.Allowance(lo.Address(), access.MustGetAddress(prbac.ROLE_ROUTER.String())),
		feeAllowance:    bar.Allowance(lo.Address(), access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())),
		orders:          lo.GetOrders().Size(),
		owners:          lo.GetOrdersByOwner().Size(),
	}
}

func unitAssertSettlementUnchanged(t *testing.T, before unitSettlementSnapshot, orderID uint64, owner address) {
	t.Helper()

	after := unitReadSettlement(orderID, owner)

	urequire.NotNil(t, before.order)
	urequire.NotNil(t, after.order)
	uassert.Equal(t, before.order.FilledInput(), after.order.FilledInput())
	uassert.Equal(t, before.order.RefundedInput(), after.order.RefundedInput())
	uassert.Equal(t, before.order.RemainingInput(), after.order.RemainingInput())
	uassert.Equal(t, before.order.GrossOutput(), after.order.GrossOutput())
	uassert.Equal(t, before.order.ExecutionFee(), after.order.ExecutionFee())
	uassert.Equal(t, before.ownerInput, after.ownerInput)
	uassert.Equal(t, before.ownerOutput, after.ownerOutput)
	uassert.Equal(t, before.escrowInput, after.escrowInput)
	uassert.Equal(t, before.escrowOutput, after.escrowOutput)
	uassert.Equal(t, before.pendingFee, after.pendingFee)
	uassert.Equal(t, before.routerAllowance, after.routerAllowance)
	uassert.Equal(t, before.feeAllowance, after.feeAllowance)
	uassert.Equal(t, before.orders, after.orders)
	uassert.Equal(t, before.owners, after.owners)
	uassert.Equal(t, orderID, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, orderID)).(uint64))
}

// newInactiveTestOrder stores no principal, a state unreachable through public
// transitions because exhausted orders are removed in the same call.
func newInactiveTestOrder(id uint64, owner address) *plimit.Order {
	order, err := plimit.NewOrder(id, owner, "in", "out", 20, 1, 0, 0, 100, time.Now().Unix()+3600)
	if err != nil {
		panic(err.Error())
	}

	order.RefundInput()

	return order
}

func unitAssertStoredOrderValueUnchanged(t *testing.T, orderStore plimit.ILimitOrderStore, orderID uint64, want any) {
	t.Helper()

	got := orderStore.GetOrders().Get(plimit.OrderKey(orderID))
	uassert.True(t, got == want, "the rejected call left the stored value in place")

	if order, ok := want.(*plimit.Order); ok && order != nil {
		uassert.Equal(t, int64(0), order.RemainingInput())
		uassert.Equal(t, int64(20), order.RefundedInput())
		uassert.Equal(t, int64(0), order.FilledInput())
	}
}

func unitRestoreConfig(cur realm, config *plimit.Config) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), config.ExecutionFeeRate())
	lo.SetMaxSlippageBps(cross(cur), config.MaxSlippageBps())
	lo.SetMinMakingAmount(cross(cur), config.MinMakingAmount())
	lo.SetDustThreshold(cross(cur), config.DustThreshold())
	lo.SetOrderDeadlines(cross(cur), config.MinOrderDuration(), config.MaxOrderDuration())
	lo.SetMaxCleanupBatchSize(cross(cur), config.MaxCleanupBatchSize())
}
