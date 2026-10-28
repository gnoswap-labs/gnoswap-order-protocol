// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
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
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)
	lo.SetExecutionFeeBps(cross(cur), 20)
	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)
	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, true)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationWithdraw, true)
	eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	println("[SCENARIO] DCA-specific halts do not block Limit order creation, execution, or owner output")

	testing.SetRealm(testing.NewUserRealm(alice))

	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	eq(int64(20), lo.GetOrder(id).ExecutionFeeBps())
	testing.SetRealm(testing.NewUserRealm(bob))

	in, out := lo.ExecuteOrder(cross(cur), id, 1000, routePath, "100")
	eq(int64(1000), in)
	eq(ownerOutputBefore+out-out*20/10000, bar.BalanceOf(alice))
	eq(true, lo.GetOrder(id) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, id)))
	eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	eq(int64(0), foo.BalanceOf(lo.Address()))
	println("[RESULT] Limit trade completed during DCA halts: input", in, "router output", out, "fee", out*20/10000, "owner net delta", bar.BalanceOf(alice)-ownerOutputBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow", foo.BalanceOf(lo.Address()))
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] DCA-specific halts do not block Limit order creation, execution, or owner output
// [RESULT] Limit trade completed during DCA halts: input 1000 router output 997 fee 1 owner net delta 996 live indexes 0 0 input escrow 0
