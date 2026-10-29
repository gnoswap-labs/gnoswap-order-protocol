package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
	"gno.land/r/gnoswap/access/v1"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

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
