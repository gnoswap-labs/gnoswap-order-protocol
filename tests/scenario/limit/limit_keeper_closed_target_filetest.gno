// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	"gno.land/p/gnoswap/order/access/manager/v0"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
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
	outsider := testutils.TestAddress("limit-outsider")
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	tokenIn := "gno.land/r/onbloc/foo.FOO"
	tokenOut := "gno.land/r/onbloc/bar.BAR"
	routePath := tokenIn + ":" + tokenOut + ":500"

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)

	ownerOutputBefore := bar.BalanceOf(alice)
	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)

	println("[SCENARIO] A closed Limit target overrides the public selector until reopened")

	// Establish the same existing partial order before changing target policy.
	testing.SetRealm(testing.NewUserRealm(bob))

	in1, out1 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	in2, out2 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")

	eq(int64(200), in1)
	eq(int64(200), in2)

	gross := out1 + out2
	eq(ownerOutputBefore+gross-gross*50/10000, bar.BalanceOf(alice))

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, true)
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, manager.PublicRole)
	testing.SetRealm(testing.NewUserRealm(outsider))
	aborts(cur, func() { lo.ExecuteOrder(cross(cur), id, 100, routePath, "100") })
	eq(int64(400), lo.GetOrder(id).FilledInput())
	eq(int64(600), lo.GetOrder(id).RemainingInput())
	eq(ownerOutputBefore+gross-gross*50/10000, bar.BalanceOf(alice))
	eq(int64(600), foo.BalanceOf(lo.Address()))
	println("[EXPECTED] closed target rejected public execution: filled", lo.GetOrder(id).FilledInput(), "remaining", lo.GetOrder(id).RemainingInput(), "owner net delta", bar.BalanceOf(alice)-ownerOutputBefore)

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, false)
	testing.SetRealm(testing.NewUserRealm(outsider))

	in3, out3 := lo.ExecuteOrder(cross(cur), id, 100, routePath, "100")
	eq(int64(100), in3)

	gross += out3
	eq(ownerOutputBefore+gross-gross*50/10000, bar.BalanceOf(alice))

	orderSnapshot := *lo.GetOrder(id)
	eq(plimit.OrderStatusPartiallyFilled, orderSnapshot.Status(time.Now().Unix()))
	eq(int64(500), orderSnapshot.FilledInput())
	eq(int64(50), orderSnapshot.ExecutionFeeBps())
	println("[RESULT] public execution after reopening: input", in3, "router output", out3, "status", orderSnapshot.Status(time.Now().Unix()), "filled", orderSnapshot.FilledInput(), "remaining", orderSnapshot.RemainingInput())
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, fn func()) {
	if !uassert.AbortsContains(t, cur, "[GNOSWAP-ORDER-LIMIT-026]", fn) {
		panic("expected closed-target rejection")
	}
}

// Output:
// [SCENARIO] A closed Limit target overrides the public selector until reopened
// [EXPECTED] closed target rejected public execution: filled 400 remaining 600 owner net delta 395
// [RESULT] public execution after reopening: input 100 router output 98 status PARTIALLY_FILLED filled 500 remaining 500
