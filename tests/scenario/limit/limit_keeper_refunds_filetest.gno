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
	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)
	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)

	println("[SCENARIO] Owner cancellation and public expiry cleanup refund escrow while Limit execution is closed")

	// Build a partial fill, then close the execution target before refund paths.
	testing.SetRealm(testing.NewUserRealm(bob))

	in1, out1 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	in2, out2 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	in3, out3 := lo.ExecuteOrder(cross(cur), id, 100, routePath, "100")

	eq(int64(200), in1)
	eq(int64(200), in2)
	eq(int64(100), in3)

	gross := out1 + out2 + out3
	eq(ownerOutputBefore+gross-gross*50/10000, bar.BalanceOf(alice))

	orderSnapshot := *lo.GetOrder(id)
	eq(int64(500), orderSnapshot.FilledInput())
	eq(int64(500), orderSnapshot.RemainingInput())

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, true)
	testing.SetRealm(testing.NewUserRealm(alice))
	eq(int64(500), lo.CancelOrder(cross(cur), id))
	eq(ownerInputBefore-500, foo.BalanceOf(alice))
	eq(true, lo.GetOrder(id) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, id)))
	eq(int64(500), orderSnapshot.FilledInput())
	eq(int64(0), orderSnapshot.RefundedInput())
	eq(int64(500), orderSnapshot.RemainingInput())
	println("[INFO] owner cancellation remained available: refund", int64(500), "owner input delta", foo.BalanceOf(alice)-ownerInputBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	expiredID := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+300)
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SkipHeights(61)

	expiredSnapshot := *lo.GetOrder(expiredID)
	eq(plimit.OrderStatusExpired, expiredSnapshot.Status(time.Now().Unix()))
	eq(int64(0), expiredSnapshot.RefundedInput())
	eq(int64(1000), expiredSnapshot.RemainingInput())
	eq(true, lo.GetOrders().Has(plimit.OrderKey(expiredID)))
	eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiredID)))
	testing.SetRealm(testing.NewUserRealm(outsider))

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	eq(1, expired)
	eq(uint64(0), cursor)
	eq(int64(1000), expiredSnapshot.RemainingInput())
	eq(int64(0), expiredSnapshot.RefundedInput())
	eq(true, lo.GetOrder(expiredID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(expiredID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiredID)))
	eq(ownerInputBefore-500, foo.BalanceOf(alice))
	eq(int64(0), foo.BalanceOf(lo.Address()))
	println("[RESULT] owner refund after execution closure:", orderSnapshot.RemainingInput(), "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow:", foo.BalanceOf(lo.Address()), "filled:", orderSnapshot.FilledInput())
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Owner cancellation and public expiry cleanup refund escrow while Limit execution is closed
// [INFO] owner cancellation remained available: refund 500 owner input delta -500 live indexes 0 0
// [RESULT] owner refund after execution closure: 500 live indexes: 0 0 input escrow: 0 filled: 500
