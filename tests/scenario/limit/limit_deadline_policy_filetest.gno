// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"
)

const maxApprove int64 = 9223372036854775806

var t = &testing.T{}

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	aliceAddr    = testutils.TestAddress("deadline-alice")
	keeperAddr   = testutils.TestAddress("deadline-keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	println("[SCENARIO] Deadline-policy updates constrain new orders without rewriting existing expiry")

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetOrderDeadlines(cross(cur), 600, 3600)
	foo.Transfer(cross(cur), aliceAddr, 5000)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	baseTime := time.Now().Unix()
	oldExpiry := baseTime + 1200
	oldOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, oldExpiry)

	eq(baseTime, time.Now().Unix())

	oldOrder := lo.GetOrder(oldOrderID)
	eq(uint64(1), oldOrderID)
	eq(int64(600), lo.GetConfig().MinOrderDuration())
	eq(int64(3600), lo.GetConfig().MaxOrderDuration())
	eq(oldExpiry, oldOrder.ExpiresAt())
	eq(plimit.OrderStatusOpen, oldOrder.Status(oldExpiry-1))
	eq(plimit.OrderStatusExpired, oldOrder.Status(oldExpiry))
	println("[INFO] initial policy: min", lo.GetConfig().MinOrderDuration(), "max", lo.GetConfig().MaxOrderDuration(), "existing order", oldOrderID, "status", oldOrder.Status(time.Now().Unix()))

	testing.SetRealm(adminRealm)
	lo.SetOrderDeadlines(cross(cur), 1800, 7200)
	eq(int64(1800), lo.GetConfig().MinOrderDuration())
	eq(int64(7200), lo.GetConfig().MaxOrderDuration())

	testing.SetRealm(aliceRealm)

	balanceBeforeRejectedCreate := foo.BalanceOf(aliceAddr)
	escrowBeforeRejectedCreate := foo.BalanceOf(lo.Address())
	allowanceBeforeRejectedCreate := foo.Allowance(aliceAddr, lo.Address())
	tooShortExpiry := time.Now().Unix() + 1200

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-008]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, tooShortExpiry)
	})
	eq(balanceBeforeRejectedCreate, foo.BalanceOf(aliceAddr))
	eq(escrowBeforeRejectedCreate, foo.BalanceOf(lo.Address()))
	eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	eq(1, lo.GetOrders().Size())
	eq(1, lo.GetOrdersByOwner().Size())

	newExpiry := baseTime + 2400
	newOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, newExpiry)
	newOrder := lo.GetOrder(newOrderID)
	updatedOldOrder := lo.GetOrder(oldOrderID)

	eq(uint64(2), newOrderID)
	eq(oldExpiry, updatedOldOrder.ExpiresAt())
	eq(newExpiry, newOrder.ExpiresAt())
	eq(plimit.OrderStatusOpen, updatedOldOrder.Status(oldExpiry-1))
	eq(plimit.OrderStatusExpired, updatedOldOrder.Status(oldExpiry))
	eq(plimit.OrderStatusOpen, newOrder.Status(newExpiry-1))
	eq(plimit.OrderStatusExpired, newOrder.Status(newExpiry))
	eq(aliceFooBefore-2000, foo.BalanceOf(aliceAddr))
	eq(int64(2000), foo.BalanceOf(lo.Address()))
	eq(2, lo.GetOrders().Size())
	eq(2, lo.GetOrdersByOwner().Size())
	println("[INFO] updated policy: min", lo.GetConfig().MinOrderDuration(), "max", lo.GetConfig().MaxOrderDuration(), "existing/new order IDs", oldOrderID, newOrderID, "live global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input debited", aliceFooBefore-foo.BalanceOf(aliceAddr), "input escrow", foo.BalanceOf(lo.Address()))
	ownerBalanceAtExpiry := foo.BalanceOf(aliceAddr)
	inputEscrowAtExpiry := foo.BalanceOf(lo.Address())
	allowanceAtExpiry := foo.Allowance(aliceAddr, lo.Address())
	routeArr := fooPath + ":" + barPath + ":500"

	testing.SkipHeights(240)
	eq(oldExpiry, time.Now().Unix())
	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 1, routeArr, "100")
	})

	oldAtExpiry := lo.GetOrder(oldOrderID)
	newAtOldExpiry := lo.GetOrder(newOrderID)

	eq(plimit.OrderStatusExpired, oldAtExpiry.Status(oldExpiry))
	eq(plimit.OrderStatusOpen, newAtOldExpiry.Status(oldExpiry))
	eq(int64(0), oldAtExpiry.FilledInput())
	eq(int64(0), newAtOldExpiry.FilledInput())
	eq(int64(1000), oldAtExpiry.RemainingInput())
	eq(int64(1000), newAtOldExpiry.RemainingInput())
	eq(ownerBalanceAtExpiry, foo.BalanceOf(aliceAddr))
	eq(inputEscrowAtExpiry, foo.BalanceOf(lo.Address()))
	eq(allowanceAtExpiry, foo.Allowance(aliceAddr, lo.Address()))
	eq(2, lo.GetOrders().Size())
	eq(2, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] at the old order's deadline: old", oldAtExpiry.Status(oldExpiry), "new", newAtOldExpiry.Status(oldExpiry), "global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input delta", foo.BalanceOf(aliceAddr)-ownerBalanceAtExpiry, "escrow", foo.BalanceOf(lo.Address()))

	testing.SkipHeights(240)
	eq(newExpiry, time.Now().Unix())
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), newOrderID, 1, routeArr, "100")
	})

	oldAtExpiry = lo.GetOrder(oldOrderID)
	newAtExpiry := lo.GetOrder(newOrderID)

	eq(plimit.OrderStatusExpired, oldAtExpiry.Status(newExpiry))
	eq(plimit.OrderStatusExpired, newAtExpiry.Status(newExpiry))
	eq(int64(0), oldAtExpiry.FilledInput())
	eq(int64(0), newAtExpiry.FilledInput())
	eq(int64(1000), oldAtExpiry.RemainingInput())
	eq(int64(1000), newAtExpiry.RemainingInput())
	eq(ownerBalanceAtExpiry, foo.BalanceOf(aliceAddr))
	eq(inputEscrowAtExpiry, foo.BalanceOf(lo.Address()))
	eq(allowanceAtExpiry, foo.Allowance(aliceAddr, lo.Address()))
	eq(2, lo.GetOrders().Size())
	eq(2, lo.GetOrdersByOwner().Size())
	println("[RESULT] at the new order's deadline: old/new", oldAtExpiry.Status(newExpiry), newAtExpiry.Status(newExpiry), "global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input delta", foo.BalanceOf(aliceAddr)-ownerBalanceAtExpiry, "principal escrow", foo.BalanceOf(lo.Address()))
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

// Output:
// [SCENARIO] Deadline-policy updates constrain new orders without rewriting existing expiry
// [INFO] initial policy: min 600 max 3600 existing order 1 status OPEN
// [INFO] updated policy: min 1800 max 7200 existing/new order IDs 1 2 live global/owner indexes 2 2 owner input debited 2000 input escrow 2000
// [EXPECTED] at the old order's deadline: old EXPIRED new OPEN global/owner indexes 2 2 owner input delta 0 escrow 2000
// [RESULT] at the new order's deadline: old/new EXPIRED EXPIRED global/owner indexes 2 2 owner input delta 0 principal escrow 2000
