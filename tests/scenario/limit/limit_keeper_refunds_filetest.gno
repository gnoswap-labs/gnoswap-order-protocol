// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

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
	executionFeeRate := lo.GetOrder(id).ExecutionFeeRate()

	println("[SCENARIO] Owner cancellation and public expiry cleanup refund escrow while Limit execution is closed")

	// Build a partial fill, then close the execution target before refund paths.
	testing.SetRealm(testing.NewUserRealm(bob))

	in1, out1 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	in2, out2 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	in3, out3 := lo.ExecuteOrder(cross(cur), id, 100, routePath, "100")

	h.Eq(int64(200), in1)
	h.Eq(int64(200), in2)
	h.Eq(int64(100), in3)

	gross := out1 + out2 + out3
	h.Eq(ownerOutputBefore+gross-gross*executionFeeRate/10000, bar.BalanceOf(alice))

	orderSnapshot := *lo.GetOrder(id)
	h.Eq(int64(500), orderSnapshot.FilledInput())
	h.Eq(int64(500), orderSnapshot.RemainingInput())

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, true)
	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(int64(500), lo.CancelOrder(cross(cur), id))
	h.Eq(ownerInputBefore-500, foo.BalanceOf(alice))
	h.Eq(true, lo.GetOrder(id) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, id)))
	h.Eq(int64(500), orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(int64(500), orderSnapshot.RemainingInput())
	println("[INFO] owner cancellation remained available: refund", int64(500), "owner input delta", foo.BalanceOf(alice)-ownerInputBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	expiredID := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+300)
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SkipHeights(61)

	expiredSnapshot := *lo.GetOrder(expiredID)
	h.Eq(plimit.OrderStatusExpired, expiredSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(0), expiredSnapshot.RefundedInput())
	h.Eq(int64(1000), expiredSnapshot.RemainingInput())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiredID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiredID)))
	testing.SetRealm(testing.NewUserRealm(outsider))

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(int64(1000), expiredSnapshot.RemainingInput())
	h.Eq(int64(0), expiredSnapshot.RefundedInput())
	h.Eq(true, lo.GetOrder(expiredID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(expiredID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiredID)))
	h.Eq(ownerInputBefore-500, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	println("[RESULT] owner refund after execution closure:", orderSnapshot.RemainingInput(), "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow:", foo.BalanceOf(lo.Address()), "filled:", orderSnapshot.FilledInput())
}

// Output:
// [SCENARIO] Owner cancellation and public expiry cleanup refund escrow while Limit execution is closed
// [INFO] owner cancellation remained available: refund 500 owner input delta -500 live indexes 0 0
// [RESULT] owner refund after execution closure: 500 live indexes: 0 0 input escrow: 0 filled: 500
