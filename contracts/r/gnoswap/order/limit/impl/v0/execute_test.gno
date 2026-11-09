package impl

import (
	"testing"
	"time"

	manager "gno.land/p/gnoswap/order/access/manager/v0"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	protocolhalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func TestExecuteOrderRejectsExpiredAndInvalidInputWithoutChangingState(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		amountIn      int64
		expiresAt     int64
		expectedError string
	}{
		{name: "zero input", amountIn: 0, expiresAt: time.Now().Unix() + 3600, expectedError: errInvalidFillAmount},
		{name: "negative input", amountIn: -1, expiresAt: time.Now().Unix() + 3600, expectedError: errInvalidFillAmount},
		{name: "input exceeds remaining principal", amountIn: 21, expiresAt: time.Now().Unix() + 3600, expectedError: errInvalidFillAmount},
		{name: "expired order", amountIn: 1, expiresAt: 1, expectedError: errOrderExpired},
	}
	caller := testutils.TestAddress("limit-exec-caller")
	target := cur.PkgPath()
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, caller)
	// The unit crossing helper runs under the implementation package, not the proxy.
	keeper.SetTargetFunctionRole(cross(cur), target, keeper.SelectorExecuteOrderSingle, keeper.LimitKeeperRole)

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			owner := testutils.TestAddress("limit-exec-owner")

			order, err := plimit.NewOrder(4, owner, "in", "out", 20, 1, 0, 0, 100, tt.expiresAt)
			if err != nil {
				t.Fatalf("NewOrder() error = %v", err)
			}

			orderStore.GetOrders().Set(plimit.OrderKey(4), order)
			orderStore.GetOrdersByOwner().Set(plimit.OwnerOrderKey(owner, 4), uint64(4))
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(caller))
			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				executeTestOrder(cross(cur), implementation, 4, tt.amountIn, "", "")
			})

			storedOrder, ok := orderStore.GetOrders().Get(plimit.OrderKey(4)).(*plimit.Order)
			if !ok || storedOrder.FilledInput() != 0 || storedOrder.RefundedInput() != 0 || storedOrder.RemainingInput() != 20 || storedOrder.GrossOutput() != 0 || storedOrder.ExecutionFee() != 0 {
				t.Fatalf("rejected execution changed stored order accounting")
			}

			ownerID, ok := orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, 4)).(uint64)
			if !ok || ownerID != 4 {
				t.Fatalf("rejected execution changed the owner index")
			}
		})
	}

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, caller)
}

func TestExecuteOrderRejectsInactiveOrInvalidStoredOrders(cur realm, t *testing.T) {
	owner := testutils.TestAddress("lim-exec-st-owner")
	tests := []struct {
		name          string
		value         any
		expectedError string
	}{
		{name: "order without remaining input", value: newInactiveTestOrder(5, owner), expectedError: errOrderNotActive},
		{name: "non-order value", value: "invalid", expectedError: errInvalidState},
		{name: "nil order pointer", value: (*plimit.Order)(nil), expectedError: errInvalidState},
	}
	caller := testutils.TestAddress("lim-exec-st-caller")
	target := cur.PkgPath()
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, caller)
	// The unit crossing helper runs under the implementation package, not the proxy.
	keeper.SetTargetFunctionRole(cross(cur), target, keeper.SelectorExecuteOrderSingle, keeper.LimitKeeperRole)

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			orderStore.GetOrders().Set(plimit.OrderKey(5), tt.value)
			orderStore.GetOrdersByOwner().Set(plimit.OwnerOrderKey(owner, 5), uint64(5))
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(caller))
			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				executeTestOrder(cross(cur), implementation, 5, 1, "", "")
			})

			unitAssertStoredOrderValueUnchanged(t, orderStore, 5, tt.value)
			uassert.Equal(t, uint64(5), orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, 5)).(uint64))
		})
	}

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, caller)
}

func TestExecuteOrderSingleSettlesPartialAndFullFillsThroughProxy(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousFeeHalt := feeSettlementIsProtocolFeeHalted()
	defer feeSettlementSetProtocolFeeHalt(cur, previousFeeHalt)

	feeSettlementSetProtocolFeeHalt(cur, false)

	const feeRate int64 = 100

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), feeRate)

	orderID := unitCreate(cur, unitAlice, 1_000, 1, time.Now().Unix()+3600)
	order := lo.GetOrder(orderID)
	uassert.True(t, order != nil, "the created order is visible through the proxy")
	uassert.Equal(t, feeRate, order.ExecutionFeeRate())

	poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	ownerInputBefore := foo.BalanceOf(unitAlice)
	keeperInputBefore := foo.BalanceOf(unitKeeper)
	keeperOutputBefore := bar.BalanceOf(unitKeeper)
	pendingBefore := lo.GetPendingExecutionFeeAmount(unitBarPath)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddress)
	proxyOutputBefore := bar.BalanceOf(lo.Address())
	ownerOutputBefore := bar.BalanceOf(unitAlice)

	actualInput1, poolOutput1 := unitExecute(cur, orderID, 400)
	uassert.Equal(t, int64(400), actualInput1)
	uassert.True(t, poolOutput1 > 0, "the partial fill receives pool output")
	fee1 := poolOutput1 * feeRate / plimit.BpsDenominator
	uassert.True(t, fee1 > 0, "the partial fill produces an execution fee")
	uassert.Equal(t, poolOutput1-fee1, bar.BalanceOf(unitAlice)-ownerOutputBefore)
	uassert.Equal(t, ownerInputBefore, foo.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(unitKeeper))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(unitKeeper))
	uassert.Equal(t, int64(400), inputEscrowBefore-foo.BalanceOf(lo.Address()))
	// The pool retains its fee in input; Limit's execution fee is paid from output.
	uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= pendingBefore+fee1)
	uassert.Equal(t, -pendingBefore, bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), poolAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))

	order = lo.GetOrder(orderID)
	uassert.True(t, order != nil, "a partial fill keeps the order active")
	uassert.Equal(t, int64(400), order.FilledInput())
	uassert.Equal(t, int64(600), order.RemainingInput())
	uassert.Equal(t, poolOutput1, order.GrossOutput())
	uassert.Equal(t, fee1, order.ExecutionFee())
	uassert.True(t, order.Status(time.Now().Unix()) == plimit.OrderStatusPartiallyFilled)

	unitPrepare(cur)

	inputEscrowBefore = foo.BalanceOf(lo.Address())
	ownerInputBefore = foo.BalanceOf(unitAlice)
	keeperInputBefore = foo.BalanceOf(unitKeeper)
	keeperOutputBefore = bar.BalanceOf(unitKeeper)
	protocolFeeBefore = bar.BalanceOf(protocolFeeAddress)
	proxyOutputBefore = bar.BalanceOf(lo.Address())
	ownerOutputBefore = bar.BalanceOf(unitAlice)

	actualInput2, poolOutput2 := unitExecute(cur, orderID, 600)
	uassert.Equal(t, int64(600), actualInput2)
	uassert.True(t, poolOutput2 > 0, "the final fill receives pool output")
	cumulativeFee := (poolOutput1 + poolOutput2) * feeRate / plimit.BpsDenominator
	fee2 := cumulativeFee - fee1
	uassert.True(t, fee2 > 0, "the final fill charges its cumulative fee increment")
	uassert.Equal(t, poolOutput2-fee2, bar.BalanceOf(unitAlice)-ownerOutputBefore)
	uassert.Equal(t, ownerInputBefore, foo.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(unitKeeper))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(unitKeeper))
	uassert.Equal(t, int64(600), inputEscrowBefore-foo.BalanceOf(lo.Address()))
	uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= fee2)
	uassert.Equal(t, int64(0), bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), poolAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))
	uassert.True(t, lo.GetOrder(orderID) == nil, "the completed order is removed")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "the completed order's owner index is removed")

	testing.SetRealm(testing.NewUserRealm(unitKeeper))
	uassert.AbortsContains(t, cur, errOrderNotFound, func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 1, unitRoute, "0")
	})
}

func TestExecuteOrderKeepsPartialRemaindersEscrowedAndRecoverable(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousFeeHalt := feeSettlementIsProtocolFeeHalted()
	defer feeSettlementSetProtocolFeeHalt(cur, previousFeeHalt)

	feeSettlementSetProtocolFeeHalt(cur, false)

	const making int64 = 1_000

	tests := []struct {
		name               string
		remainder          int64
		feeRate            int64
		withdrawalHalt     bool
		recoverByLaterFill bool
	}{
		{name: "one-unit remainder", remainder: 1},
		{name: "99-unit fee-bearing remainder recovered by later fill", remainder: 99, feeRate: 1_000, recoverByLaterFill: true},
		{name: "100-unit fee-bearing remainder remains held during withdrawal halt", remainder: 100, feeRate: 1_000, withdrawalHalt: true},
		{name: "101-unit remainder", remainder: 101},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			unitPrepare(cur)

			var targetWasHalted, globalWasHalted bool
			if tt.withdrawalHalt {
				targetWasHalted, globalWasHalted = unitReadOrderHaltSwitch(cur, halt.TargetLimit, halt.OperationWithdraw)
				defer unitRestoreOrderHaltSwitches(cur, halt.TargetLimit, halt.OperationWithdraw, targetWasHalted, globalWasHalted)
			}

			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetExecutionFeeRate(cross(cur), tt.feeRate)
			orderID := unitCreate(cur, unitAlice, making, 1, time.Now().Unix()+3600)
			ownerInputAfterCreate := foo.BalanceOf(unitAlice)
			ownerOutputBefore := bar.BalanceOf(unitAlice)
			inputEscrowBefore := foo.BalanceOf(lo.Address())

			unitPrepare(cur)
			actualInput, poolOutput := unitExecute(cur, orderID, making-tt.remainder)
			uassert.Equal(t, making-tt.remainder, actualInput)
			uassert.True(t, poolOutput > 0, "the partial fill receives pool output")

			firstFee := poolOutput * tt.feeRate / plimit.BpsDenominator
			if tt.feeRate > 0 {
				uassert.True(t, firstFee > 0, "the partial fill charges an execution fee")
			}

			uassert.Equal(t, poolOutput-firstFee, bar.BalanceOf(unitAlice)-ownerOutputBefore)
			uassert.Equal(t, ownerInputAfterCreate, foo.BalanceOf(unitAlice))
			uassert.Equal(t, -(making - tt.remainder), foo.BalanceOf(lo.Address())-inputEscrowBefore)

			order := lo.GetOrder(orderID)
			uassert.True(t, order != nil, "the partial remainder keeps the order active")
			uassert.Equal(t, making-tt.remainder, order.FilledInput())
			uassert.Equal(t, tt.remainder, order.RemainingInput())
			uassert.Equal(t, int64(0), order.RefundedInput())
			uassert.Equal(t, firstFee, order.ExecutionFee())
			uassert.True(t, order.Status(time.Now().Unix()) == plimit.OrderStatusPartiallyFilled)
			uassert.Equal(t, orderID, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)).(uint64))

			if tt.withdrawalHalt {
				unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationWithdraw, true)

				beforeRejectedCancel := unitReadSettlement(orderID, unitAlice)
				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.AbortsContains(t, cur, errHalted, func() {
					lo.CancelOrder(cross(cur), orderID)
				})
				unitAssertSettlementUnchanged(t, beforeRejectedCancel, orderID, unitAlice)
				unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationWithdraw, false)
			}

			if tt.recoverByLaterFill {
				unitPrepare(cur)

				ownerOutputBeforeRecovery := bar.BalanceOf(unitAlice)
				inputEscrowBeforeRecovery := foo.BalanceOf(lo.Address())
				recoveredInput, recoveredOutput := unitExecute(cur, orderID, tt.remainder)
				uassert.Equal(t, tt.remainder, recoveredInput)
				uassert.True(t, recoveredOutput > 0, "the later fill recovers the escrowed remainder")

				totalFee := (poolOutput + recoveredOutput) * tt.feeRate / plimit.BpsDenominator
				uassert.Equal(t, recoveredOutput-(totalFee-firstFee), bar.BalanceOf(unitAlice)-ownerOutputBeforeRecovery)
				uassert.Equal(t, ownerInputAfterCreate, foo.BalanceOf(unitAlice))
				uassert.Equal(t, -tt.remainder, foo.BalanceOf(lo.Address())-inputEscrowBeforeRecovery)
				uassert.True(t, lo.GetOrder(orderID) == nil, "the later full fill removes the order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "the later full fill removes the owner index")
			} else {
				testing.SetRealm(testing.NewUserRealm(unitAlice))

				refunded := lo.CancelOrder(cross(cur), orderID)
				uassert.Equal(t, tt.remainder, refunded)
				uassert.Equal(t, tt.remainder, foo.BalanceOf(unitAlice)-ownerInputAfterCreate)
				uassert.Equal(t, -making, foo.BalanceOf(lo.Address())-inputEscrowBefore)
				uassert.True(t, lo.GetOrder(orderID) == nil, "cancellation removes the active order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "cancellation removes the owner index")
			}
		})
	}
}

func TestLimitKeeperPolicyGuardsRealSettlement(cur realm, t *testing.T) {
	cases := []struct {
		name     string
		caller   address
		public   bool
		closed   bool
		grantDCA bool
		allowed  bool
	}{
		{name: "limit keeper fills", caller: unitKeeper, allowed: true},
		{name: "DCA role does not authorize Limit", caller: unitBob, grantDCA: true},
		{name: "administrator has no keeper bypass", caller: unitAdmin},
		{name: "public selector permits non-keeper", caller: unitBob, public: true, allowed: true},
		{name: "closed target rejects a keeper", caller: unitKeeper, closed: true},
	}

	for _, tt := range cases {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			unitPrepare(cur)

			config := lo.GetConfig()
			defer unitRestoreConfig(cur, config)

			lo.SetExecutionFeeRate(cross(cur), 0)

			role := keeper.GetTargetFunctionRole(keeper.LimitTarget, keeper.SelectorExecuteOrderSingle)

			closed := keeper.IsTargetClosed(keeper.LimitTarget)
			defer unitRestoreKeeperPolicy(cur, role, closed)

			keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, keeper.LimitKeeperRole)

			if tt.public {
				keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, manager.PublicRole)
			}

			if tt.grantDCA {
				keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, unitBob)
				defer unitRevokeDCARole(cur)
			}

			keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, tt.closed)
			id := unitCreate(cur, unitAlice, 1000, 500, time.Now().Unix()+3600)
			ownerIn, ownerOut := foo.BalanceOf(unitAlice), bar.BalanceOf(unitAlice)
			escrow := foo.BalanceOf(lo.Address())

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if !tt.allowed {
				uassert.AbortsContains(t, cur, errNotKeeper, func() {
					lo.ExecuteOrderSingle(cross(cur), id, 1000, unitRoute, "0")
				})
				uassert.Equal(t, int64(0), lo.GetOrder(id).FilledInput())
				uassert.Equal(t, ownerIn, foo.BalanceOf(unitAlice))
				uassert.Equal(t, ownerOut, bar.BalanceOf(unitAlice))
				uassert.Equal(t, escrow, foo.BalanceOf(lo.Address()))
				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.Equal(t, int64(1000), lo.CancelOrder(cross(cur), id))

				return
			}

			input, output := lo.ExecuteOrderSingle(cross(cur), id, 1000, unitRoute, "0")
			unitLastPoolTime = time.Now().Unix()

			uassert.Equal(t, int64(1000), input)
			uassert.Equal(t, ownerIn, foo.BalanceOf(unitAlice))
			uassert.Equal(t, ownerOut+output, bar.BalanceOf(unitAlice))
			uassert.Equal(t, escrow-1000, foo.BalanceOf(lo.Address()))
			uassert.True(t, lo.GetOrder(id) == nil, "settlement removes the order")
		})
	}
}

func TestLimitKeeperCheckPrecedesOrderLookup(cur realm, t *testing.T) {
	for _, tt := range []struct {
		name   string
		caller address
		error  string
	}{
		{name: "outsider", caller: unitBob, error: errNotKeeper},
		{name: "keeper", caller: unitKeeper, error: errOrderNotFound},
	} {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			unitPrepare(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))
			uassert.AbortsContains(t, cur, tt.error, func() {
				lo.ExecuteOrderSingle(cross(cur), ^uint64(0), 0, "", "")
			})
		})
	}
}

func TestLimitKeeperGrantRevokeRegrantSettlesOneFundedOrder(cur realm, t *testing.T) {
	unitPrepare(cur)

	keeperAddress := testutils.TestAddress("lim-trans-keeper")
	originalRole := keeper.GetTargetFunctionRole(keeper.LimitTarget, keeper.SelectorExecuteOrderSingle)
	originalClosed := keeper.IsTargetClosed(keeper.LimitTarget)

	originalMembershipSince := keeper.GetRoleMemberSince(keeper.DCAKeeperRole, keeperAddress)
	defer unitRestoreKeeperTransitionPolicy(cur, originalRole, originalClosed, keeperAddress, originalMembershipSince)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, keeper.DCAKeeperRole)
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, false)
	uassert.True(t, keeper.GetTargetFunctionRole(keeper.LimitTarget, keeper.SelectorExecuteOrderSingle) == keeper.DCAKeeperRole, "the Limit execute selector is reassigned to the DCA keeper role")
	uassert.True(t, !keeper.IsAuthorized(keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, keeperAddress), "ungranted account is denied by the reassigned selector")

	orderID := unitCreate(cur, unitAlice, 1_000, 500, time.Now().Unix()+3_600)
	defer unitCancelTransitionOrder(cur, orderID)

	ownerInputAfterCreate := foo.BalanceOf(unitAlice)
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	ownerOutputBefore := bar.BalanceOf(unitAlice)
	keeperInputBefore := foo.BalanceOf(keeperAddress)
	keeperOutputBefore := bar.BalanceOf(keeperAddress)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddress)
	uassert.True(t, keeper.HasRole(keeper.DCAKeeperRole, keeperAddress), "the granted keeper is an active role member")
	uassert.True(t, keeper.IsAuthorized(keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, keeperAddress), "the reassigned selector authorizes the granted keeper")

	testing.SetRealm(testing.NewUserRealm(keeperAddress))

	partialInput, partialOutput := lo.ExecuteOrderSingle(cross(cur), orderID, 400, unitRoute, "0")
	unitLastPoolTime = time.Now().Unix()

	uassert.Equal(t, int64(400), partialInput)
	uassert.True(t, partialOutput > 0, "the grant permits a positive partial fill")

	partialOrder := lo.GetOrder(orderID)
	if partialOrder == nil {
		t.Fatalf("partially filled order was removed")
	}

	uassert.Equal(t, int64(400), partialOrder.FilledInput())
	uassert.Equal(t, int64(600), partialOrder.RemainingInput())
	uassert.Equal(t, ownerInputAfterCreate, foo.BalanceOf(unitAlice))
	uassert.Equal(t, ownerOutputBefore+partialOutput-partialOutput*feeRate/plimit.BpsDenominator, bar.BalanceOf(unitAlice))

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, keeperAddress)
	uassert.True(t, !keeper.HasRole(keeper.DCAKeeperRole, keeperAddress), "revocation removes keeper membership")

	beforeRejectedFill := unitReadSettlement(orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(keeperAddress))
	uassert.AbortsContains(t, cur, errNotKeeper, func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 600, unitRoute, "0")
	})
	unitAssertSettlementUnchanged(t, beforeRejectedFill, orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddress)
	uassert.True(t, keeper.HasRole(keeper.DCAKeeperRole, keeperAddress), "regrant restores keeper membership")

	testing.SetRealm(testing.NewUserRealm(keeperAddress))

	finalInput, finalOutput := lo.ExecuteOrderSingle(cross(cur), orderID, 600, unitRoute, "0")
	unitLastPoolTime = time.Now().Unix()

	uassert.Equal(t, int64(600), finalInput)
	uassert.True(t, finalOutput > 0, "the regranted keeper completes the order")
	uassert.True(t, lo.GetOrder(orderID) == nil, "the completed order is removed")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "completion removes the owner's order index")
	uassert.Equal(t, ownerInputAfterCreate, foo.BalanceOf(unitAlice))

	totalOutput := partialOutput + finalOutput
	uassert.Equal(t, ownerOutputBefore+totalOutput-totalOutput*feeRate/plimit.BpsDenominator, bar.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(keeperAddress))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(keeperAddress))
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
				lo.ExecuteOrderSingle(cross(cur), orderID, remainingBeforeReject, unitRoute, "0")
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
			uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), access.MustGetAddress(prbac.ROLE_POOL.String())))
			uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))
			uassert.True(t, lo.GetOrder(orderID) == nil, "the resumed fill removes the completed order")
			uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "completion removes the owner index")

			testing.SetRealm(testing.NewUserRealm(unitKeeper))
			uassert.AbortsContains(t, cur, errOrderNotFound, func() {
				lo.ExecuteOrderSingle(cross(cur), orderID, 1, unitRoute, "0")
			})
		})
	}
}
func TestRouterHaltDoesNotBlockLimitPoolFillAndPoolHaltDoes(cur realm, t *testing.T) {
	previousRouterHalt := protocolhalt.IsHaltedRouter()
	previousPoolHalt := protocolhalt.IsHaltedPool()

	defer func() {
		testing.SetRealm(testing.NewUserRealm(unitAdmin))
		protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypeRouter, previousRouterHalt)
		protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypePool, previousPoolHalt)
	}()

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypeRouter, false)
	protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypePool, false)
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousOrderHalts := unitHaltTransitionClearSwitches(cur)
	defer unitHaltTransitionRestoreSwitches(cur, previousOrderHalts)

	lo.SetExecutionFeeRate(cross(cur), 0)
	orderID := unitCreate(cur, unitAlice, 500, 1, time.Now().Unix()+3600)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))

	protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypeRouter, true)
	input, output := unitExecute(cur, orderID, 200)
	uassert.Equal(t, int64(200), input)
	uassert.True(t, output > 0, "a pool-backed Limit fill succeeds while Router is halted")

	order := lo.GetOrder(orderID)
	uassert.True(t, order != nil, "the order remains active after the partial fill")
	uassert.Equal(t, int64(200), order.FilledInput())
	uassert.Equal(t, int64(300), order.RemainingInput())

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypePool, true)

	before := unitReadSettlement(orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitKeeper))
	uassert.AbortsContains(t, cur, "halted: pool", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 300, unitRoute, "0")
	})
	unitAssertSettlementUnchanged(t, before, orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	protocolhalt.SetOperationStatus(cross(cur), protocolhalt.OpTypePool, false)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(300), lo.CancelOrder(cross(cur), orderID))
}

func TestExecuteOrderSingleRejectsInvalidRouteAndPriceLimit(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 0)
	orderID := unitCreate(cur, unitAlice, 500, 1, time.Now().Unix()+3600)
	before := unitReadSettlement(orderID, unitAlice)

	invalidRoutes := []string{
		unitFooPath + ":" + unitBarPath,
		unitFooPath + ":" + unitBarPath + ":0",
		unitFooPath + ":" + unitBarPath + ":not-a-fee",
		unitBarPath + ":" + unitFooPath + ":500",
		unitFooPath + ":" + unitBarPath + ":500:" + unitBarPath,
	}

	testing.SetRealm(testing.NewUserRealm(unitKeeper))

	for _, route := range invalidRoutes {
		uassert.AbortsContains(t, cur, errInvalidRoute, func() {
			lo.ExecuteOrderSingle(cross(cur), orderID, 100, route, "0")
		})
		unitAssertSettlementUnchanged(t, before, orderID, unitAlice)
	}

	uassert.AbortsContains(t, cur, errInvalidPriceLimit, func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 100, unitRoute, "not-a-decimal")
	})
	unitAssertSettlementUnchanged(t, before, orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(500), lo.CancelOrder(cross(cur), orderID))
}
