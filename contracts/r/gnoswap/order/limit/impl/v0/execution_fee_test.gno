package impl

import (
	"math"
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

func TestSetExecutionFeeRateBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	uassert.True(t, limitConfigGovernanceAddr.IsValid(), "the governance role must be set")
	uassert.NotEqual(t, limitConfigAdminAddr, limitConfigGovernanceAddr)

	tests := []struct {
		name                 string
		caller               address
		executionFeeRate     int64
		wantExecutionFeeRate int64
		expectedError        string
	}{
		{name: "zero fee", caller: limitConfigAdminAddr, executionFeeRate: 0, wantExecutionFeeRate: 0},
		{name: "maximum fee by governance", caller: limitConfigGovernanceAddr, executionFeeRate: plimit.MaxExecutionFeeRate, wantExecutionFeeRate: plimit.MaxExecutionFeeRate},
		{name: "negative fee preserves policy", caller: limitConfigAdminAddr, executionFeeRate: -1, wantExecutionFeeRate: 17, expectedError: errInvalidExecutionFeeRate},
		{name: "fee above limit preserves policy", caller: limitConfigGovernanceAddr, executionFeeRate: plimit.MaxExecutionFeeRate + 1, wantExecutionFeeRate: 17, expectedError: errInvalidExecutionFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestExecutionFeeRate(cross(cur), implementation, 17)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestExecutionFeeRate(cross(cur), implementation, tt.executionFeeRate)
				})
			} else {
				setTestExecutionFeeRate(cross(cur), implementation, tt.executionFeeRate)
			}

			if got := orderStore.GetConfig().ExecutionFeeRate(); got != tt.wantExecutionFeeRate {
				t.Fatalf("execution fee rate after %s = %d, want %d", tt.name, got, tt.wantExecutionFeeRate)
			}
		})
	}
}

func TestExecuteOrderUsesSnapshottedCumulativeFeeAcrossFills(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousFeeHalt := feeSettlementIsProtocolFeeHalted()
	defer feeSettlementSetProtocolFeeHalt(cur, previousFeeHalt)

	feeSettlementSetProtocolFeeHalt(cur, false)

	const feeRate int64 = 1_000

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), feeRate)
	orderID := unitCreate(cur, unitAlice, 1_000, 1, time.Now().Unix()+3600)

	// Changing policy after creation must not change this order's rate.
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 0)
	order := lo.GetOrder(orderID)
	uassert.True(t, order != nil, "the order remains visible through the proxy")
	uassert.Equal(t, feeRate, order.ExecutionFeeRate())
	uassert.Equal(t, int64(0), lo.GetConfig().ExecutionFeeRate())

	poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	pendingBefore := lo.GetPendingExecutionFeeAmount(unitBarPath)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddress)
	proxyOutputBefore := bar.BalanceOf(lo.Address())
	ownerInputBefore := foo.BalanceOf(unitAlice)
	ownerOutputBefore := bar.BalanceOf(unitAlice)
	keeperInputBefore := foo.BalanceOf(unitKeeper)
	keeperOutputBefore := bar.BalanceOf(unitKeeper)

	actualInput1, poolOutput1 := unitExecute(cur, orderID, 10)
	uassert.Equal(t, int64(10), actualInput1)
	uassert.True(t, poolOutput1 > 0 && poolOutput1 < 10, "the first small fill has positive pool output below one fee unit")
	fee1 := poolOutput1 * feeRate / plimit.BpsDenominator
	uassert.Equal(t, int64(0), fee1)
	uassert.Equal(t, poolOutput1, bar.BalanceOf(unitAlice)-ownerOutputBefore)
	uassert.Equal(t, ownerInputBefore, foo.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(unitKeeper))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(unitKeeper))
	uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= pendingBefore)
	uassert.Equal(t, -pendingBefore, bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), poolAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))

	unitPrepare(cur)

	protocolFeeBefore = bar.BalanceOf(protocolFeeAddress)
	proxyOutputBefore = bar.BalanceOf(lo.Address())
	ownerOutputBefore = bar.BalanceOf(unitAlice)

	actualInput2, poolOutput2 := unitExecute(cur, orderID, 10)
	uassert.Equal(t, int64(10), actualInput2)
	uassert.True(t, poolOutput2 > 0 && poolOutput2 < 10, "the second small fill has positive pool output below one fee unit")
	cumulativeOutput := poolOutput1 + poolOutput2
	uassert.True(t, cumulativeOutput >= 10 && cumulativeOutput < 20, "the two fills cross exactly one cumulative fee boundary")
	cumulativeFee := cumulativeOutput * feeRate / plimit.BpsDenominator
	fee2 := cumulativeFee - fee1
	uassert.Equal(t, int64(1), cumulativeFee)
	uassert.Equal(t, poolOutput2-fee2, bar.BalanceOf(unitAlice)-ownerOutputBefore)
	uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= fee2)
	uassert.Equal(t, int64(0), bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), poolAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))

	order = lo.GetOrder(orderID)
	uassert.True(t, order != nil, "the partially filled order remains active")
	uassert.Equal(t, int64(20), order.FilledInput())
	uassert.Equal(t, cumulativeOutput, order.GrossOutput())
	uassert.Equal(t, cumulativeFee, order.ExecutionFee())
	uassert.Equal(t, feeRate, order.ExecutionFeeRate())

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(980), lo.CancelOrder(cross(cur), orderID))
	uassert.True(t, lo.GetOrder(orderID) == nil, "cleanup removes the remaining order")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "cleanup removes the owner index")
}

func TestExecuteOrderDefersAndFlushesPendingFeeOnZeroFeeFill(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousFeeHalt := feeSettlementIsProtocolFeeHalted()
	defer feeSettlementSetProtocolFeeHalt(cur, previousFeeHalt)

	feeSettlementSetProtocolFeeHalt(cur, false)

	const feeRate int64 = 1_000

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), feeRate)
	firstOrderID := unitCreate(cur, unitAlice, 1_000, 1, time.Now().Unix()+3600)
	secondOrderID := unitCreate(cur, unitBob, 1_000, 1, time.Now().Unix()+3600)

	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
	pendingBefore := lo.GetPendingExecutionFeeAmount(unitBarPath)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddress)
	proxyOutputBefore := bar.BalanceOf(lo.Address())
	ownerInputBefore := foo.BalanceOf(unitAlice)
	ownerOutputBefore := bar.BalanceOf(unitAlice)
	keeperInputBefore := foo.BalanceOf(unitKeeper)
	keeperOutputBefore := bar.BalanceOf(unitKeeper)

	feeSettlementSetProtocolFeeHalt(cur, true)
	actualInput1, poolOutput1 := unitExecute(cur, firstOrderID, 1_000)
	uassert.Equal(t, int64(1_000), actualInput1)
	uassert.True(t, poolOutput1 > 0, "the halted fill still executes the pool swap")
	fee1 := poolOutput1 * feeRate / plimit.BpsDenominator
	uassert.True(t, fee1 > 0, "the halted fill accrues an execution fee")
	uassert.Equal(t, poolOutput1-fee1, bar.BalanceOf(unitAlice)-ownerOutputBefore)
	uassert.Equal(t, ownerInputBefore, foo.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(unitKeeper))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(unitKeeper))
	uassert.Equal(t, pendingBefore+fee1, lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, fee1, bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore)
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), poolAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))
	uassert.True(t, lo.GetOrder(firstOrderID) == nil, "the fully filled order is removed while its fee is pending")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, firstOrderID)) == nil, "the completed order's owner index is removed")

	feeSettlementSetProtocolFeeHalt(cur, false)
	unitPrepare(cur)

	pendingToFlush := lo.GetPendingExecutionFeeAmount(unitBarPath)
	protocolFeeBefore = bar.BalanceOf(protocolFeeAddress)
	proxyOutputBefore = bar.BalanceOf(lo.Address())
	ownerInputBefore = foo.BalanceOf(unitBob)
	ownerOutputBefore = bar.BalanceOf(unitBob)

	actualInput2, poolOutput2 := unitExecute(cur, secondOrderID, 10)
	uassert.Equal(t, int64(10), actualInput2)
	uassert.True(t, poolOutput2 > 0 && poolOutput2 < 10, "the second fill has positive pool output below one fee unit")
	fee2 := poolOutput2 * feeRate / plimit.BpsDenominator
	uassert.Equal(t, int64(0), fee2)
	uassert.Equal(t, poolOutput2, bar.BalanceOf(unitBob)-ownerOutputBefore)
	// Resuming collection can also flush the pool's deferred protocol fee.
	// Limit's exact pending debit is independently checked at its custody below.
	uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= pendingToFlush)
	uassert.Equal(t, -pendingToFlush, bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), poolAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))

	order := lo.GetOrder(secondOrderID)
	uassert.True(t, order != nil, "the zero-fee fill keeps its remaining principal active")
	uassert.Equal(t, int64(990), order.RemainingInput())
	uassert.Equal(t, int64(0), order.ExecutionFee())
	testing.SetRealm(testing.NewUserRealm(unitBob))
	uassert.Equal(t, int64(990), lo.CancelOrder(cross(cur), secondOrderID))
	uassert.True(t, lo.GetOrder(secondOrderID) == nil, "cleanup removes the remaining order")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, secondOrderID)) == nil, "cleanup removes the owner index")
}

func TestCollectPendingExecutionFeeWithoutAnotherFill(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousFeeHalt := feeSettlementIsProtocolFeeHalted()
	defer feeSettlementSetProtocolFeeHalt(cur, previousFeeHalt)

	previousSwitches := unitHaltTransitionClearSwitches(cur)
	defer unitHaltTransitionRestoreSwitches(cur, previousSwitches)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 1_000)
	orderID := unitCreate(cur, unitAlice, 1_000, 1, time.Now().Unix()+3600)
	feeSettlementSetProtocolFeeHalt(cur, true)
	_, output := unitExecute(cur, orderID, 1_000)
	uassert.True(t, output > 0)
	uassert.True(t, lo.GetOrder(orderID) == nil, "the last order is fully settled")

	pendingBefore := lo.GetPendingExecutionFeeAmount(unitBarPath)
	uassert.True(t, pendingBefore > 0, "the last fill leaves a fee to collect")

	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddress)
	escrowBefore := bar.BalanceOf(lo.Address())
	callerBefore := bar.BalanceOf(unitBob)

	// A non-keeper can retry, but a protocol fee halt retains custody.
	testing.SetRealm(testing.NewUserRealm(unitBob))

	for i := 0; i < 2; i++ {
		forwarded, pending := lo.CollectPendingExecutionFee(cross(cur), unitBarPath)
		uassert.Equal(t, int64(0), forwarded)
		uassert.Equal(t, pendingBefore, pending)
		uassert.Equal(t, escrowBefore, bar.BalanceOf(lo.Address()))
		uassert.Equal(t, pendingBefore, lo.GetPendingExecutionFeeAmount(unitBarPath))
	}

	feeSettlementSetProtocolFeeHalt(cur, false)

	for _, target := range []string{halt.TargetLimit, halt.TargetAll} {
		unitSetOrderHalt(cur, target, halt.OperationWithdraw, true)
		testing.SetRealm(testing.NewUserRealm(unitBob))
		uassert.AbortsContains(t, cur, errHalted, func() {
			lo.CollectPendingExecutionFee(cross(cur), unitBarPath)
		})
		uassert.Equal(t, pendingBefore, lo.GetPendingExecutionFeeAmount(unitBarPath))
		uassert.Equal(t, escrowBefore, bar.BalanceOf(lo.Address()))
		unitSetOrderHalt(cur, target, halt.OperationWithdraw, false)
	}

	// Execution halts do not prevent forwarding already-earned fees.
	unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationExecute, true)
	testing.SetRealm(testing.NewUserRealm(unitBob))

	forwarded, pending := lo.CollectPendingExecutionFee(cross(cur), unitBarPath)
	uassert.Equal(t, pendingBefore, forwarded)
	uassert.Equal(t, int64(0), pending)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, pendingBefore, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore)
	uassert.Equal(t, -pendingBefore, bar.BalanceOf(lo.Address())-escrowBefore)
	uassert.Equal(t, callerBefore, bar.BalanceOf(unitBob))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))

	// Repeating collection or choosing an unrelated token cannot spend custody.
	for _, tokenPath := range []string{unitBarPath, unitFooPath} {
		forwarded, pending = lo.CollectPendingExecutionFee(cross(cur), tokenPath)
		uassert.Equal(t, int64(0), forwarded)
		uassert.Equal(t, int64(0), pending)
	}

	uassert.Equal(t, pendingBefore, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore)
	uassert.Equal(t, callerBefore, bar.BalanceOf(unitBob))
}

func TestCollectExecutionFeeOverflow(cur realm, t *testing.T) {
	orderStore := newInitializedLimitOrderStore(cur)
	implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)
	orderStore.GetPendingExecutionFees().Set(unitBarPath, int64(math.MaxInt64))

	uassert.PanicsContains(t, cur, "int64 addition overflow", func() {
		implementation.collectExecutionFee(0, cur, unitBarPath, 1)
	})
	uassert.Equal(t, int64(math.MaxInt64), orderStore.GetPendingExecutionFees().Get(unitBarPath).(int64))
}
