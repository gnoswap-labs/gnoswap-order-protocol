// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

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
	lo.SetOrderDeadlines(cross(cur), 60, 7776000)
	foo.Transfer(cross(cur), aliceAddr, 5000)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	baseTime := time.Now().Unix()
	tooShortInitialExpiry := baseTime + 59
	tooLongInitialExpiry := baseTime + 7776001

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-008]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, tooShortInitialExpiry)
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-009]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, tooLongInitialExpiry)
	})

	oldExpiry := baseTime + 1200
	oldOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, oldExpiry)

	h.Eq(baseTime, time.Now().Unix())

	oldOrder := lo.GetOrder(oldOrderID)
	h.Eq(uint64(1), oldOrderID)
	h.Eq(int64(60), lo.GetConfig().MinOrderDuration())
	h.Eq(int64(7776000), lo.GetConfig().MaxOrderDuration())
	h.Eq(oldExpiry, oldOrder.ExpiresAt())
	h.Eq(plimit.OrderStatusOpen, oldOrder.Status(oldExpiry-1))
	h.Eq(plimit.OrderStatusExpired, oldOrder.Status(oldExpiry))
	println("[INFO] initial policy: min", lo.GetConfig().MinOrderDuration(), "max", lo.GetConfig().MaxOrderDuration(), "existing order", oldOrderID, "status", oldOrder.Status(time.Now().Unix()))

	testing.SetRealm(adminRealm)
	lo.SetOrderDeadlines(cross(cur), 1800, 7200)
	h.Eq(int64(1800), lo.GetConfig().MinOrderDuration())
	h.Eq(int64(7200), lo.GetConfig().MaxOrderDuration())

	testing.SetRealm(aliceRealm)

	balanceBeforeRejectedCreate := foo.BalanceOf(aliceAddr)
	escrowBeforeRejectedCreate := foo.BalanceOf(lo.Address())
	allowanceBeforeRejectedCreate := foo.Allowance(aliceAddr, lo.Address())
	tooShortExpiry := time.Now().Unix() + 1200

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-008]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, tooShortExpiry)
	})
	h.Eq(balanceBeforeRejectedCreate, foo.BalanceOf(aliceAddr))
	h.Eq(escrowBeforeRejectedCreate, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-007]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, 0)
	})
	h.Eq(balanceBeforeRejectedCreate, foo.BalanceOf(aliceAddr))
	h.Eq(escrowBeforeRejectedCreate, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(oldOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, oldOrderID)))
	h.Eq(true, lo.GetOrder(2) == nil)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-007]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, -1)
	})
	h.Eq(balanceBeforeRejectedCreate, foo.BalanceOf(aliceAddr))
	h.Eq(escrowBeforeRejectedCreate, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(oldOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, oldOrderID)))
	h.Eq(true, lo.GetOrder(2) == nil)

	newExpiry := baseTime + 2400
	newOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, newExpiry)
	newOrder := lo.GetOrder(newOrderID)
	updatedOldOrder := lo.GetOrder(oldOrderID)

	h.Eq(uint64(2), newOrderID)
	h.Eq(oldExpiry, updatedOldOrder.ExpiresAt())
	h.Eq(newExpiry, newOrder.ExpiresAt())
	h.Eq(plimit.OrderStatusOpen, updatedOldOrder.Status(oldExpiry-1))
	h.Eq(plimit.OrderStatusExpired, updatedOldOrder.Status(oldExpiry))
	h.Eq(plimit.OrderStatusOpen, newOrder.Status(newExpiry-1))
	h.Eq(plimit.OrderStatusExpired, newOrder.Status(newExpiry))
	h.Eq(aliceFooBefore-2000, foo.BalanceOf(aliceAddr))
	h.Eq(int64(2000), foo.BalanceOf(lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	minBoundaryExpiry := baseTime + lo.GetConfig().MinOrderDuration()
	minBoundaryID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, minBoundaryExpiry)
	maxBoundaryExpiry := baseTime + lo.GetConfig().MaxOrderDuration()
	maxBoundaryID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, maxBoundaryExpiry)

	h.Eq(uint64(3), minBoundaryID)
	h.Eq(uint64(4), maxBoundaryID)
	h.Eq(minBoundaryExpiry, lo.GetOrder(minBoundaryID).ExpiresAt())
	h.Eq(maxBoundaryExpiry, lo.GetOrder(maxBoundaryID).ExpiresAt())
	h.Eq(4, lo.GetOrders().Size())
	h.Eq(4, lo.GetOrdersByOwner().Size())
	h.Eq(aliceFooBefore-2200, foo.BalanceOf(aliceAddr))
	h.Eq(int64(2200), foo.BalanceOf(lo.Address()))
	h.Eq(int64(100), lo.CancelOrder(cross(cur), minBoundaryID))
	h.Eq(int64(100), lo.CancelOrder(cross(cur), maxBoundaryID))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Eq(aliceFooBefore-2000, foo.BalanceOf(aliceAddr))
	h.Eq(int64(2000), foo.BalanceOf(lo.Address()))
	println("[INFO] updated policy: min", lo.GetConfig().MinOrderDuration(), "max", lo.GetConfig().MaxOrderDuration(), "existing/new order IDs", oldOrderID, newOrderID, "live global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input debited", aliceFooBefore-foo.BalanceOf(aliceAddr), "input escrow", foo.BalanceOf(lo.Address()))
	ownerBalanceAtExpiry := foo.BalanceOf(aliceAddr)
	inputEscrowAtExpiry := foo.BalanceOf(lo.Address())
	allowanceAtExpiry := foo.Allowance(aliceAddr, lo.Address())
	routeArr := fooPath + ":" + barPath + ":500"

	testing.SkipHeights(240)
	h.Eq(oldExpiry, time.Now().Unix())
	testing.SetRealm(keeperRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 1, routeArr, "100")
	})

	oldAtExpiry := lo.GetOrder(oldOrderID)
	newAtOldExpiry := lo.GetOrder(newOrderID)

	h.Eq(plimit.OrderStatusExpired, oldAtExpiry.Status(oldExpiry))
	h.Eq(plimit.OrderStatusOpen, newAtOldExpiry.Status(oldExpiry))
	h.Eq(int64(0), oldAtExpiry.FilledInput())
	h.Eq(int64(0), newAtOldExpiry.FilledInput())
	h.Eq(int64(1000), oldAtExpiry.RemainingInput())
	h.Eq(int64(1000), newAtOldExpiry.RemainingInput())
	h.Eq(ownerBalanceAtExpiry, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowAtExpiry, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceAtExpiry, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] at the old order's deadline: old", oldAtExpiry.Status(oldExpiry), "new", newAtOldExpiry.Status(oldExpiry), "global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input delta", foo.BalanceOf(aliceAddr)-ownerBalanceAtExpiry, "escrow", foo.BalanceOf(lo.Address()))

	testing.SkipHeights(240)
	h.Eq(newExpiry, time.Now().Unix())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), newOrderID, 1, routeArr, "100")
	})

	oldAtExpiry = lo.GetOrder(oldOrderID)
	newAtExpiry := lo.GetOrder(newOrderID)

	h.Eq(plimit.OrderStatusExpired, oldAtExpiry.Status(newExpiry))
	h.Eq(plimit.OrderStatusExpired, newAtExpiry.Status(newExpiry))
	h.Eq(int64(0), oldAtExpiry.FilledInput())
	h.Eq(int64(0), newAtExpiry.FilledInput())
	h.Eq(int64(1000), oldAtExpiry.RemainingInput())
	h.Eq(int64(1000), newAtExpiry.RemainingInput())
	h.Eq(ownerBalanceAtExpiry, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowAtExpiry, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceAtExpiry, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	println("[RESULT] at the new order's deadline: old/new", oldAtExpiry.Status(newExpiry), newAtExpiry.Status(newExpiry), "global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input delta", foo.BalanceOf(aliceAddr)-ownerBalanceAtExpiry, "principal escrow", foo.BalanceOf(lo.Address()))
}

// Output:
// [SCENARIO] Deadline-policy updates constrain new orders without rewriting existing expiry
// [INFO] initial policy: min 60 max 7776000 existing order 1 status OPEN
// [INFO] updated policy: min 1800 max 7200 existing/new order IDs 1 2 live global/owner indexes 2 2 owner input debited 2000 input escrow 2000
// [EXPECTED] at the old order's deadline: old EXPIRED new OPEN global/owner indexes 2 2 owner input delta 0 escrow 2000
// [RESULT] at the new order's deadline: old/new EXPIRED EXPIRED global/owner indexes 2 2 owner input delta 0 principal escrow 2000
