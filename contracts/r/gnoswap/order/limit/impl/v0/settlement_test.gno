package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func TestExecuteOrderSettlesPartialAndFullFillsThroughProxy(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousFeeHalt := feeSettlementIsProtocolFeeHalted()
	defer feeSettlementSetProtocolFeeHalt(cur, previousFeeHalt)

	feeSettlementSetProtocolFeeHalt(cur, false)

	const feeRate int64 = 100

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), feeRate)
	lo.SetDustThreshold(cross(cur), 0)

	orderID := unitCreate(cur, unitAlice, 1_000, 1, time.Now().Unix()+3600)
	order := lo.GetOrder(orderID)
	uassert.True(t, order != nil, "the created order is visible through the proxy")
	uassert.Equal(t, feeRate, order.ExecutionFeeRate())

	routerAddress := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	ownerInputBefore := foo.BalanceOf(unitAlice)
	keeperInputBefore := foo.BalanceOf(unitKeeper)
	keeperOutputBefore := bar.BalanceOf(unitKeeper)
	pendingBefore := lo.GetPendingExecutionFeeAmount(unitBarPath)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddress)
	proxyOutputBefore := bar.BalanceOf(lo.Address())
	ownerOutputBefore := bar.BalanceOf(unitAlice)

	actualInput1, routerOutput1 := unitExecute(cur, orderID, 400)
	uassert.Equal(t, int64(400), actualInput1)
	uassert.True(t, routerOutput1 > 0, "the partial fill receives router output")
	fee1 := routerOutput1 * feeRate / plimit.BpsDenominator
	uassert.True(t, fee1 > 0, "the partial fill produces an execution fee")
	uassert.Equal(t, routerOutput1-fee1, bar.BalanceOf(unitAlice)-ownerOutputBefore)
	uassert.Equal(t, ownerInputBefore, foo.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(unitKeeper))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(unitKeeper))
	uassert.Equal(t, int64(400), inputEscrowBefore-foo.BalanceOf(lo.Address()))
	// ProtocolFee also receives pool fees; exact Limit debits are checked at custody.
	uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= pendingBefore+fee1)
	uassert.Equal(t, -pendingBefore, bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), routerAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))

	order = lo.GetOrder(orderID)
	uassert.True(t, order != nil, "a partial fill keeps the order active")
	uassert.Equal(t, int64(400), order.FilledInput())
	uassert.Equal(t, int64(600), order.RemainingInput())
	uassert.Equal(t, routerOutput1, order.GrossOutput())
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

	actualInput2, routerOutput2 := unitExecute(cur, orderID, 600)
	uassert.Equal(t, int64(600), actualInput2)
	uassert.True(t, routerOutput2 > 0, "the final fill receives router output")
	cumulativeFee := (routerOutput1 + routerOutput2) * feeRate / plimit.BpsDenominator
	fee2 := cumulativeFee - fee1
	uassert.True(t, fee2 > 0, "the final fill charges its cumulative fee increment")
	uassert.Equal(t, routerOutput2-fee2, bar.BalanceOf(unitAlice)-ownerOutputBefore)
	uassert.Equal(t, ownerInputBefore, foo.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(unitKeeper))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(unitKeeper))
	uassert.Equal(t, int64(600), inputEscrowBefore-foo.BalanceOf(lo.Address()))
	uassert.True(t, bar.BalanceOf(protocolFeeAddress)-protocolFeeBefore >= fee2)
	uassert.Equal(t, int64(0), bar.BalanceOf(lo.Address())-proxyOutputBefore)
	uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))
	uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), routerAddress))
	uassert.Equal(t, int64(0), bar.Allowance(lo.Address(), protocolFeeAddress))
	uassert.True(t, lo.GetOrder(orderID) == nil, "the completed order is removed")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "the completed order's owner index is removed")

	testing.SetRealm(testing.NewUserRealm(unitKeeper))
	uassert.AbortsContains(t, cur, errOrderNotFound, func() {
		lo.ExecuteOrder(cross(cur), orderID, 1, unitRoute, "100")
	})
}

func TestExecuteOrderDustRefundBoundariesAndCurrentConfig(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousFeeHalt := feeSettlementIsProtocolFeeHalted()
	defer feeSettlementSetProtocolFeeHalt(cur, previousFeeHalt)

	feeSettlementSetProtocolFeeHalt(cur, false)

	const making int64 = 1_000

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 0)

	tests := []struct {
		name              string
		thresholdAtCreate int64
		thresholdAtFill   int64
		remainder         int64
		refund            int64
	}{
		{name: "remainder exactly at threshold is refunded", thresholdAtCreate: 10, thresholdAtFill: 10, remainder: 10, refund: 10},
		{name: "remainder above threshold stays escrowed", thresholdAtCreate: 10, thresholdAtFill: 10, remainder: 11},
		{name: "zero threshold disables dust refund", thresholdAtCreate: 0, thresholdAtFill: 0, remainder: 1},
		{name: "updated threshold applies to an existing order", thresholdAtCreate: 10, thresholdAtFill: 20, remainder: 15, refund: 15},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			unitPrepare(cur)
			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetDustThreshold(cross(cur), tt.thresholdAtCreate)
			orderID := unitCreate(cur, unitAlice, making, 1, time.Now().Unix()+3600)
			ownerInputAfterCreate := foo.BalanceOf(unitAlice)
			ownerOutputBefore := bar.BalanceOf(unitAlice)

			// Dust threshold is mutable policy, not an order snapshot.
			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetDustThreshold(cross(cur), tt.thresholdAtFill)
			unitPrepare(cur)

			inputEscrowBefore := foo.BalanceOf(lo.Address())
			actualInput, routerOutput := unitExecute(cur, orderID, making-tt.remainder)
			uassert.Equal(t, making-tt.remainder, actualInput)
			uassert.True(t, routerOutput > 0, "the fill receives router output")
			uassert.Equal(t, routerOutput, bar.BalanceOf(unitAlice)-ownerOutputBefore)
			uassert.Equal(t, int64(0), foo.Allowance(lo.Address(), access.MustGetAddress(prbac.ROLE_ROUTER.String())))
			uassert.Equal(t, int64(0), lo.GetPendingExecutionFeeAmount(unitBarPath))

			if tt.refund > 0 {
				uassert.True(t, lo.GetOrder(orderID) == nil, "dust completion removes the order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "dust completion removes the owner index")
				uassert.Equal(t, tt.refund, foo.BalanceOf(unitAlice)-ownerInputAfterCreate)
				uassert.Equal(t, -making, foo.BalanceOf(lo.Address())-inputEscrowBefore)

				return
			}

			order := lo.GetOrder(orderID)
			uassert.True(t, order != nil, "a remainder above the threshold stays active")
			uassert.Equal(t, tt.remainder, order.RemainingInput())
			uassert.Equal(t, int64(0), order.RefundedInput())
			uassert.True(t, order.Status(time.Now().Unix()) == plimit.OrderStatusPartiallyFilled)
			uassert.Equal(t, ownerInputAfterCreate, foo.BalanceOf(unitAlice))
			uassert.Equal(t, -(making - tt.remainder), foo.BalanceOf(lo.Address())-inputEscrowBefore)
			uassert.Equal(t, orderID, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)).(uint64))

			testing.SetRealm(testing.NewUserRealm(unitAlice))

			refunded := lo.CancelOrder(cross(cur), orderID)
			uassert.Equal(t, tt.remainder, refunded)
			uassert.Equal(t, tt.remainder, foo.BalanceOf(unitAlice)-ownerInputAfterCreate)
			uassert.Equal(t, -making, foo.BalanceOf(lo.Address())-inputEscrowBefore)
			uassert.True(t, lo.GetOrder(orderID) == nil, "cancellation removes the active order")
			uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "cancellation removes the owner index")
		})
	}
}
