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
	outsider := testutils.TestAddress("limit-outsider")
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

	println("[SCENARIO] Global Limit halts apply the execute and withdrawal matrix without an administrator bypass")

	// Global execute halt still permits deposits and owner refunds.
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, true)
	testing.SetRealm(testing.NewUserRealm(alice))

	expiringID := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+300)
	refundableID := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 100, 90, 0, time.Now().Unix()+3600)
	eq(int64(100), lo.CancelOrder(cross(cur), refundableID))
	eq(true, lo.GetOrder(refundableID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(refundableID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, refundableID)))
	eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(cur, halt.OperationExecute, func() { lo.ExecuteOrder(cross(cur), expiringID, 100, routePath, "100") })
	testing.SetRealm(testing.NewUserRealm(admin))
	aborts(cur, halt.OperationExecute, func() { lo.ExecuteOrder(cross(cur), expiringID, 100, routePath, "100") })
	eq(plimit.OrderStatusOpen, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	eq(int64(0), lo.GetOrder(expiringID).FilledInput())
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	eq(ownerOutputBefore, bar.BalanceOf(alice))
	println("[EXPECTED] global execute halt left cancellable order open:", lo.GetOrder(expiringID).Status(time.Now().Unix()), "filled", lo.GetOrder(expiringID).FilledInput(), "input escrow", foo.BalanceOf(lo.Address()), "owner input delta", foo.BalanceOf(alice)-ownerInputBefore)

	// After expiry, global withdrawal halt blocks every refund path until recovery.
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, true)
	testing.SkipHeights(61)
	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(cur, halt.OperationWithdraw, func() {
		lo.CreateOrder(cross(cur), tokenIn, tokenOut, 100, 90, 0, time.Now().Unix()+3600)
	})
	aborts(cur, halt.OperationWithdraw, func() { lo.CancelOrder(cross(cur), expiringID) })
	testing.SetRealm(testing.NewUserRealm(outsider))
	aborts(cur, halt.OperationWithdraw, func() { lo.CleanupExpiredOrders(cross(cur), 0, 10) })
	testing.SetRealm(testing.NewUserRealm(admin))
	aborts(cur, halt.OperationWithdraw, func() { lo.CleanupExpiredOrders(cross(cur), 0, 10) })

	expiringSnapshot := *lo.GetOrder(expiringID)
	eq(plimit.OrderStatusExpired, expiringSnapshot.Status(time.Now().Unix()))
	eq(int64(0), expiringSnapshot.RefundedInput())
	eq(int64(1000), expiringSnapshot.RemainingInput())
	eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	println("[INFO] global withdrawal halt retained expired escrow: status", expiringSnapshot.Status(time.Now().Unix()), "refunded", expiringSnapshot.RefundedInput(), "remaining", expiringSnapshot.RemainingInput(), "input escrow", foo.BalanceOf(lo.Address()))

	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false)
	testing.SetRealm(testing.NewUserRealm(outsider))

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	eq(1, expired)
	eq(uint64(0), cursor)
	eq(int64(1000), expiringSnapshot.RemainingInput())
	eq(int64(0), expiringSnapshot.RefundedInput())
	eq(true, lo.GetOrder(expiringID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	eq(ownerInputBefore, foo.BalanceOf(alice))
	eq(int64(0), foo.BalanceOf(lo.Address()))
	println("[RESULT] global cleanup returned", expired, "expired order; live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow", foo.BalanceOf(lo.Address()), "owner input delta", foo.BalanceOf(alice)-ownerInputBefore)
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
// [SCENARIO] Global Limit halts apply the execute and withdrawal matrix without an administrator bypass
// [EXPECTED] global execute halt left cancellable order open: OPEN filled 0 input escrow 1000 owner input delta -1000
// [INFO] global withdrawal halt retained expired escrow: status EXPIRED refunded 0 remaining 1000 input escrow 1000
// [RESULT] global cleanup returned 1 expired order; live indexes 0 0 input escrow 0 owner input delta 0
