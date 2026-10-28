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

	println("[SCENARIO] Limit withdrawal halt blocks deposits, execution, cancellation, and cleanup until recovery")

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(cur, halt.OperationWithdraw, func() {
		lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	})
	aborts(cur, halt.OperationWithdraw, func() { lo.CancelOrder(cross(cur), id) })
	aborts(cur, halt.OperationWithdraw, func() { lo.CleanupExpiredOrders(cross(cur), 0, 10) })
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(cur, halt.OperationWithdraw, func() { lo.ExecuteOrder(cross(cur), id, 400, routePath, "100") })
	testing.SetRealm(testing.NewUserRealm(admin))
	aborts(cur, halt.OperationWithdraw, func() { lo.ExecuteOrder(cross(cur), id, 400, routePath, "100") })
	eq(1, lo.GetOrders().Size())
	eq(plimit.OrderStatusOpen, lo.GetOrder(id).Status(time.Now().Unix()))
	eq(int64(0), lo.GetOrder(id).FilledInput())
	eq(int64(0), lo.GetOrder(id).RefundedInput())
	eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	eq(ownerOutputBefore, bar.BalanceOf(alice))
	println("[EXPECTED] withdraw halt preserved order:", lo.GetOrders().Size(), "status", lo.GetOrder(id).Status(time.Now().Unix()), "filled", lo.GetOrder(id).FilledInput(), "refunded", lo.GetOrder(id).RefundedInput(), "input escrow", foo.BalanceOf(lo.Address()))

	// Administrative reads, implementation upgrades, and recovery remain open.
	eq(int64(50), lo.GetConfig().ExecutionFeeBps())
	eq(int64(0), lo.GetOrder(id).FilledInput())
	lo.SetExecutionFeeBps(cross(cur), 20)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	eq(int64(20), lo.GetConfig().ExecutionFeeBps())
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
	testing.SetRealm(testing.NewUserRealm(bob))

	in, out := lo.ExecuteOrder(cross(cur), id, 400, routePath, "100")
	eq(int64(400), in)
	eq(ownerOutputBefore+out-out*50/10000, bar.BalanceOf(alice))
	eq(int64(400), lo.GetOrder(id).FilledInput())
	println("[INFO] execution resumed: input", in, "router output", out, "fee", lo.GetOrder(id).ExecutionFee(), "owner net delta", bar.BalanceOf(alice)-ownerOutputBefore, "filled", lo.GetOrder(id).FilledInput())

	testing.SetRealm(testing.NewUserRealm(alice))
	eq(int64(600), lo.CancelOrder(cross(cur), id))
	eq(true, lo.GetOrder(id) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, id)))
	eq(ownerInputBefore-400, foo.BalanceOf(alice))
	eq(int64(0), foo.BalanceOf(lo.Address()))
	println("[RESULT] owner cancellation after recovery: refund", int64(600), "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input delta", foo.BalanceOf(alice)-ownerInputBefore)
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
// [SCENARIO] Limit withdrawal halt blocks deposits, execution, cancellation, and cleanup until recovery
// [EXPECTED] withdraw halt preserved order: 1 status OPEN filled 0 refunded 0 input escrow 1000
// [INFO] execution resumed: input 400 router output 398 fee 1 owner net delta 397 filled 400
// [RESULT] owner cancellation after recovery: refund 600 live indexes 0 0 owner input delta -400
