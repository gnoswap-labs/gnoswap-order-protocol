// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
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
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	tokenIn := "gno.land/r/onbloc/foo.FOO"
	tokenOut := "gno.land/r/onbloc/bar.BAR"
	routePath := tokenIn + ":" + tokenOut + ":500"

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, alice)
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

	println("[SCENARIO] Limit execution follows the selector's remapped keeper role on an existing order")

	// A fill under the original selector role remains part of the same order.
	testing.SetRealm(testing.NewUserRealm(bob))

	in1, out1 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	eq(int64(200), in1)
	eq(ownerOutputBefore+out1-out1*50/10000, bar.BalanceOf(alice))

	// Remapping the selector makes the old Limit role insufficient while the
	// backup role can continue execution without changing order terms.
	testing.SetRealm(testing.NewUserRealm(admin))

	backup := keeper.AddRole(cross(cur), "LIMIT_BACKUP_KEEPER")
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, backup)
	keeper.GrantRole(cross(cur), backup, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(cur, func() { lo.ExecuteOrder(cross(cur), id, 200, routePath, "100") })
	eq(int64(200), lo.GetOrder(id).FilledInput())
	eq(ownerOutputBefore+out1-out1*50/10000, bar.BalanceOf(alice))
	testing.SetRealm(testing.NewUserRealm(bob))

	in2, out2 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	eq(int64(200), in2)

	gross := out1 + out2

	eq(int64(400), lo.GetOrder(id).FilledInput())
	eq(ownerOutputBefore+gross-gross*50/10000, bar.BalanceOf(alice))
	println("[RESULT] backup-role repeated fill: cumulative input", lo.GetOrder(id).FilledInput(), "gross output", gross, "owner net delta", bar.BalanceOf(alice)-ownerOutputBefore)
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, fn func()) {
	if !uassert.AbortsContains(t, cur, "[GNOSWAP-ORDER-LIMIT-026]", fn) {
		panic("expected selector role rejection")
	}
}

// Output:
// [SCENARIO] Limit execution follows the selector's remapped keeper role on an existing order
// [RESULT] backup-role repeated fill: cumulative input 400 gross output 396 owner net delta 395
