// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	"gno.land/r/gnoswap/position"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

var t = &testing.T{}

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice := testutils.TestAddress("limit-owner")
	bob := testutils.TestAddress("limit-executor")
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	tokenIn := "gno.land/r/onbloc/foo.FOO"
	tokenOut := "gno.land/r/onbloc/bar.BAR"
	routePath := tokenIn + ":" + tokenOut + ":500"

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, admin)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)
	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)
	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)

	println("[SCENARIO] A Limit execute halt blocks keeper and administrator fills but leaves owner refunds available")

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(cur, halt.OperationExecute, func() { lo.ExecuteOrder(cross(cur), id, 100, routePath, "100") })
	testing.SetRealm(testing.NewUserRealm(admin))
	aborts(cur, halt.OperationExecute, func() { lo.ExecuteOrder(cross(cur), id, 100, routePath, "100") })
	eq(plimit.OrderStatusOpen, lo.GetOrder(id).Status(time.Now().Unix()))
	eq(int64(0), lo.GetOrder(id).FilledInput())
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	eq(ownerOutputBefore, bar.BalanceOf(alice))
	eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	println("[EXPECTED] execute halt left order open:", lo.GetOrder(id).Status(time.Now().Unix()), "filled", lo.GetOrder(id).FilledInput(), "input escrow", foo.BalanceOf(lo.Address()), "owner output delta", bar.BalanceOf(alice)-ownerOutputBefore)

	testing.SetRealm(testing.NewUserRealm(alice))
	eq(int64(1000), lo.CancelOrder(cross(cur), id))
	eq(true, lo.GetOrder(id) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, id)))
	eq(ownerInputBefore, foo.BalanceOf(alice))
	eq(int64(0), foo.BalanceOf(lo.Address()))
	eq(ownerOutputBefore, bar.BalanceOf(alice))
	println("[RESULT] execute halt did not block owner refund: refund", int64(1000), "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow", foo.BalanceOf(lo.Address()), "owner input delta", foo.BalanceOf(alice)-ownerInputBefore)
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, operation string, fn func()) {
	if !uassert.AbortsContains(t, cur, "[GNOSWAP-ORDER-LIMIT-027]", fn) {
		panic("expected halt rejection for " + operation)
	}
}

// Output:
// [SCENARIO] A Limit execute halt blocks keeper and administrator fills but leaves owner refunds available
// [EXPECTED] execute halt left order open: OPEN filled 0 input escrow 1000 owner output delta 0
// [RESULT] execute halt did not block owner refund: refund 1000 live indexes 0 0 input escrow 0 owner input delta 0
