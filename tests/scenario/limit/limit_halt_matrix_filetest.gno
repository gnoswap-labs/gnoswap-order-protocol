// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	bar "gno.land/r/onbloc/bar"
	foo "gno.land/r/onbloc/foo"
)

const (
	fooPath    = "gno.land/r/onbloc/foo.FOO"
	barPath    = "gno.land/r/onbloc/bar.BAR"
	maxApprove = 9223372036854775806
)

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice := testutils.TestAddress("limit-owner")
	keeperAddr := testutils.TestAddress("limit-executor")
	outsider := testutils.TestAddress("limit-outsider")
	routePath := fooPath + ":" + barPath + ":500"

	// Keep the actor in the filetest frame explicit; fixture helpers forward
	// calls from this realm and do not switch identities on their own.
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, admin)
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, fooPath, alice, 5_000_000_000)
	h.Fund(0, cur, barPath, alice, 5_000_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), maxApprove)

	println("[SCENARIO] 1. A Limit execute halt rejects new orders and keeper/admin fills but leaves owner cancellation available")

	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)
	executeHaltedID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)
	h.Eq(true, halt.IsHalted(halt.TargetLimit, halt.OperationExecute))
	testing.SetRealm(testing.NewUserRealm(alice))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	})
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))
	h.Eq(true, lo.GetOrder(2) == nil)

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrder(cross(cur), executeHaltedID, 100, routePath, "100")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(executeHaltedID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(executeHaltedID).FilledInput())
	h.Eq(int64(1000), lo.GetOrder(executeHaltedID).RemainingInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrder(cross(cur), executeHaltedID, 100, routePath, "100")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(executeHaltedID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(executeHaltedID).FilledInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), executeHaltedID))
	h.Eq(true, lo.GetOrder(executeHaltedID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))
	h.Eq(ownerInputBefore, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	println("[RESULT] 1. Keeper and admin fills were blocked; owner cancellation refunded 1000 and removed both indexes")

	println("[SCENARIO] 2. A Limit withdrawal halt blocks execution and withdrawals but allows creation until recovery")

	withdrawInputBefore := foo.BalanceOf(alice)
	withdrawOutputBefore := bar.BalanceOf(alice)

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
	h.Eq(false, halt.IsHalted(halt.TargetLimit, halt.OperationExecute))
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawHaltedID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(withdrawInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	h.Eq(true, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawCreatedID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Eq(uint64(withdrawHaltedID+1), withdrawCreatedID)
	h.Eq(withdrawInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawCreatedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawCreatedID)))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CancelOrder(cross(cur), withdrawHaltedID)
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(withdrawHaltedID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(withdrawHaltedID).FilledInput())
	h.Eq(int64(0), lo.GetOrder(withdrawHaltedID).RefundedInput())
	h.Eq(withdrawInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawOutputBefore, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawCreatedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawCreatedID)))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CleanupExpiredOrders(cross(cur), 0, 10)
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(withdrawHaltedID).Status(time.Now().Unix()))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrder(cross(cur), withdrawHaltedID, 400, routePath, "100")
	})
	h.Eq(int64(0), lo.GetOrder(withdrawHaltedID).FilledInput())
	h.Eq(int64(1000), lo.GetOrder(withdrawHaltedID).RemainingInput())
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(withdrawOutputBefore, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawCreatedID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrder(cross(cur), withdrawHaltedID, 400, routePath, "100")
	})
	h.Eq(int64(0), lo.GetOrder(withdrawHaltedID).FilledInput())
	h.Eq(int64(0), lo.GetOrder(withdrawHaltedID).RefundedInput())
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(withdrawOutputBefore, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawCreatedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawCreatedID)))

	// Configuration and the implementation upgrade remain available while
	// withdrawals are halted; each order keeps its creation-time fee snapshot.
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	h.Eq(int64(0), lo.GetOrder(withdrawHaltedID).FilledInput())
	lo.SetExecutionFeeRate(cross(cur), 20)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	h.Eq(int64(20), lo.GetConfig().ExecutionFeeRate())
	h.Eq(int64(15), lo.GetOrder(withdrawHaltedID).ExecutionFeeRate())
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(int64(100), lo.CancelOrder(cross(cur), withdrawCreatedID))
	h.Eq(true, lo.GetOrder(withdrawCreatedID) == nil)
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(withdrawInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SetRealm(testing.NewUserRealm(keeperAddr))

	in, out := lo.ExecuteOrder(cross(cur), withdrawHaltedID, 400, routePath, "100")
	fee := h.FeeFor(out, lo.GetOrder(withdrawHaltedID).ExecutionFeeRate())
	h.Eq(int64(400), in)
	h.Eq(withdrawOutputBefore+out-fee, bar.BalanceOf(alice))
	h.Eq(int64(400), lo.GetOrder(withdrawHaltedID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(withdrawHaltedID).RemainingInput())
	h.Eq(fee, lo.GetOrder(withdrawHaltedID).ExecutionFee())
	h.Eq(int64(15), lo.GetOrder(withdrawHaltedID).ExecutionFeeRate())
	h.Eq(withdrawInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	println("[INFO] 2. Withdrawal recovery resumed execution: input", in, "router output", out, "fee", fee, "filled", lo.GetOrder(withdrawHaltedID).FilledInput())

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(int64(600), lo.CancelOrder(cross(cur), withdrawHaltedID))
	h.Eq(true, lo.GetOrder(withdrawHaltedID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(withdrawHaltedID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(withdrawInputBefore-400, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawOutputBefore+out-fee, bar.BalanceOf(alice))
	println("[RESULT] 2. After recovery owner cancellation refunded 600 remaining FOO and deleted both indexes")

	println("[SCENARIO] 3. Global execute and withdrawal halts apply without an administrator bypass")

	globalInputBefore := foo.BalanceOf(alice)
	globalOutputBefore := bar.BalanceOf(alice)

	testing.SetRealm(testing.NewUserRealm(alice))

	expiringID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+300)
	refundableID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)

	h.Eq(globalInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, true)
	h.Eq(true, halt.IsHalted(halt.TargetAll, halt.OperationExecute))

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(int64(100), lo.CancelOrder(cross(cur), refundableID))
	h.Eq(true, lo.GetOrder(refundableID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(refundableID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, refundableID)))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(globalInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(globalOutputBefore, bar.BalanceOf(alice))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	})
	h.Eq(true, lo.GetOrder(refundableID+1) == nil)
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(globalInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrder(cross(cur), expiringID, 100, routePath, "100")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).FilledInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(globalInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(globalOutputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrder(cross(cur), expiringID, 100, routePath, "100")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).FilledInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(globalInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(globalOutputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	println("[EXPECTED] 3. Global execute halt blocked new orders and keeper/admin fills while allowing cancellation")

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, false)
	h.Eq(false, halt.IsHalted(halt.TargetAll, halt.OperationExecute))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, true)
	h.Eq(true, halt.IsHalted(halt.TargetAll, halt.OperationWithdraw))
	testing.SkipHeights(61)

	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawAllowedID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Eq(refundableID+1, withdrawAllowedID)
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).FilledInput())
	h.Eq(int64(0), lo.GetOrder(expiringID).RefundedInput())
	h.Eq(int64(1000), lo.GetOrder(expiringID).RemainingInput())
	h.Eq(globalInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CancelOrder(cross(cur), expiringID)
	})
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).RefundedInput())
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(globalInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))

	testing.SetRealm(testing.NewUserRealm(outsider))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CleanupExpiredOrders(cross(cur), 0, 10)
	})
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).RefundedInput())
	h.Eq(int64(1000), lo.GetOrder(expiringID).RemainingInput())
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(globalInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CleanupExpiredOrders(cross(cur), 0, 10)
	})

	expiringSnapshot := *lo.GetOrder(expiringID)
	h.Eq(plimit.OrderStatusExpired, expiringSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(0), expiringSnapshot.RefundedInput())
	h.Eq(int64(1000), expiringSnapshot.RemainingInput())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(globalInputBefore-1100, foo.BalanceOf(alice))
	println("[INFO] 3. Global withdrawal halt retained expired escrow, blocked withdrawals, and allowed order creation")

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetAll, halt.OperationWithdraw))
	testing.SetRealm(testing.NewUserRealm(outsider))

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(int64(1000), expiringSnapshot.RemainingInput())
	h.Eq(int64(0), expiringSnapshot.RefundedInput())
	h.Eq(true, lo.GetOrder(expiringID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(globalInputBefore-100, foo.BalanceOf(alice))
	h.Eq(int64(100), foo.BalanceOf(lo.Address()))
	h.Eq(globalOutputBefore, bar.BalanceOf(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(int64(100), lo.CancelOrder(cross(cur), withdrawAllowedID))
	h.Eq(true, lo.GetOrder(withdrawAllowedID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(globalInputBefore, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(globalOutputBefore, bar.BalanceOf(alice))
	println("[RESULT] 3. Global withdrawal recovery let an outsider cleanup refund 1000 and remove both indexes")

	println("[SCENARIO] 4. DCA-specific execute and withdrawal halts do not affect Limit orders")
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, true)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationWithdraw, true)
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	h.Eq(int64(20), lo.GetConfig().ExecutionFeeRate())

	testing.SetRealm(testing.NewUserRealm(alice))
	dcaIsolationInputBefore := foo.BalanceOf(alice)
	dcaIsolationOutputBefore := bar.BalanceOf(alice)
	dcaIsolationID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(int64(20), lo.GetOrder(dcaIsolationID).ExecutionFeeRate())
	h.Eq(dcaIsolationInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	testing.SetRealm(testing.NewUserRealm(keeperAddr))

	dcaFeeRate := lo.GetOrder(dcaIsolationID).ExecutionFeeRate()
	in, out = lo.ExecuteOrder(cross(cur), dcaIsolationID, 1000, routePath, "100")
	dcaFee := h.FeeFor(out, dcaFeeRate)
	h.Eq(int64(1000), in)
	h.Eq(dcaIsolationOutputBefore+out-dcaFee, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrder(dcaIsolationID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(dcaIsolationID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, dcaIsolationID)))
	h.Eq(dcaIsolationInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	println("[RESULT] 4. Limit filled during DCA halts: input", in, "router output", out, "fee", dcaFee, "owner net delta", bar.BalanceOf(alice)-dcaIsolationOutputBefore)

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(false, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	println("[RESULT] 4. DCA execute and withdrawal halts were independently cleared")
}

// Output:
// [SCENARIO] 1. A Limit execute halt rejects new orders and keeper/admin fills but leaves owner cancellation available
// [RESULT] 1. Keeper and admin fills were blocked; owner cancellation refunded 1000 and removed both indexes
// [SCENARIO] 2. A Limit withdrawal halt blocks execution and withdrawals but allows creation until recovery
// [INFO] 2. Withdrawal recovery resumed execution: input 400 router output 398 fee 0 filled 400
// [RESULT] 2. After recovery owner cancellation refunded 600 remaining FOO and deleted both indexes
// [SCENARIO] 3. Global execute and withdrawal halts apply without an administrator bypass
// [EXPECTED] 3. Global execute halt blocked new orders and keeper/admin fills while allowing cancellation
// [INFO] 3. Global withdrawal halt retained expired escrow, blocked withdrawals, and allowed order creation
// [RESULT] 3. Global withdrawal recovery let an outsider cleanup refund 1000 and remove both indexes
// [SCENARIO] 4. DCA-specific execute and withdrawal halts do not affect Limit orders
// [RESULT] 4. Limit filled during DCA halts: input 1000 router output 997 fee 1 owner net delta 996
// [RESULT] 4. DCA execute and withdrawal halts were independently cleared
