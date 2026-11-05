// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
	routePath       = fooPath + ":" + barPath + ":500"
	making    int64 = 10_000
)

var (
	admin    = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	owner    = testutils.TestAddress("remainder-owner")
	executor = testutils.TestAddress("remainder-keeper")
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(admin))
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, fooPath, owner, 5_000_000_000)
	h.Fund(0, cur, barPath, owner, 5_000_000_000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, executor)
	lo.SetExecutionFeeRate(cross(cur), 50)
	testing.SetRealm(testing.NewUserRealm(owner))
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), 1_000_000)

	runResidual(cur, 1, "cancel")
	runResidual(cur, 99, "expire")
	runResidual(cur, 100, "halt")
	runResidual(cur, 101, "fill")
	runResidual(cur, 0, "fill")
	println("[SCENARIO] small remainders persist until explicit settlement")
}

func runResidual(cur realm, residual int64, settlement string) {
	testing.SetRealm(testing.NewUserRealm(owner))
	ownerInput := foo.BalanceOf(owner)
	ownerOutput := bar.BalanceOf(owner)
	escrowInput := foo.BalanceOf(lo.Address())
	id := lo.CreateOrder(cross(cur), fooPath, barPath, making, 1, 0, time.Now().Unix()+600)

	if settlement == "halt" {
		testing.SetRealm(testing.NewUserRealm(admin))
		halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	}

	testing.SetRealm(testing.NewUserRealm(executor))

	actual, output := lo.ExecuteOrder(cross(cur), id, making-residual, routePath, "100")
	h.Eq(making-residual, actual)
	h.Eq(ownerInput-making, foo.BalanceOf(owner))
	h.Eq(escrowInput+residual, foo.BalanceOf(lo.Address()))
	h.Eq(ownerOutput+output-h.FeeFor(output, 50), bar.BalanceOf(owner))

	if residual == 0 {
		assertRemoved(id)
		return
	}

	order := lo.GetOrder(id)
	h.Ok(order != nil, "positive residual must remain pending")
	h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
	h.Eq(actual, order.FilledInput())
	h.Eq(residual, order.RemainingInput())
	h.Eq(int64(0), order.RefundedInput())
	h.OrderIndexes(true, lo.GetOrders().Has(plimit.OrderKey(id)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owner, id)))

	switch settlement {
	case "fill":
		actual, finalOutput := lo.ExecuteOrder(cross(cur), id, residual, routePath, "100")
		h.Eq(residual, actual)
		h.Eq(ownerInput-making, foo.BalanceOf(owner))
		h.Eq(ownerOutput+output+finalOutput-h.FeeFor(output+finalOutput, 50), bar.BalanceOf(owner))
	case "expire":
		testing.SkipHeights(121)
		h.Eq(plimit.OrderStatusExpired, lo.GetOrder(id).Status(time.Now().Unix()))
		count, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
		h.Eq(1, count)
		h.Eq(uint64(0), cursor)
		h.Eq(ownerInput-making+residual, foo.BalanceOf(owner))
	default:
		testing.SetRealm(testing.NewUserRealm(owner))

		if settlement == "halt" {
			h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
				lo.CancelOrder(cross(cur), id)
			})
			h.Eq(residual, lo.GetOrder(id).RemainingInput())
			testing.SetRealm(testing.NewUserRealm(admin))
			halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
			testing.SetRealm(testing.NewUserRealm(owner))
		}

		h.Eq(residual, lo.CancelOrder(cross(cur), id))
		h.Eq(ownerInput-making+residual, foo.BalanceOf(owner))
	}

	h.Eq(escrowInput, foo.BalanceOf(lo.Address()))
	assertRemoved(id)
}

func assertRemoved(id uint64) {
	h.Eq(true, lo.GetOrder(id) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(id)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owner, id)))
}

// Output:
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-027]"
// [SCENARIO] small remainders persist until explicit settlement
