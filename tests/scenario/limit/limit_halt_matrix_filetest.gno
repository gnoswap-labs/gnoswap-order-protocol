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
	h.PrintConfig()

	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)
	executeHaltedID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Info("execute-halt order created", "order_id", executeHaltedID, "making_amount", lo.GetOrder(executeHaltedID).MakingAmount(), "minimum_output", lo.GetOrder(executeHaltedID).TakingAmount(), "owner_input_debit", ownerInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "remaining_input", lo.GetOrder(executeHaltedID).RemainingInput(), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(executeHaltedID)
	h.PrintEscrow()

	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)
	h.Eq(true, halt.IsHalted(halt.TargetLimit, halt.OperationExecute))
	h.Info("Limit execute halt enabled", "limit_execute_halted", halt.IsHalted(halt.TargetLimit, halt.OperationExecute), "order_id", executeHaltedID, "filled_input", lo.GetOrder(executeHaltedID).FilledInput(), "remaining_input", lo.GetOrder(executeHaltedID).RemainingInput(), "input_escrow", foo.BalanceOf(lo.Address()))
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

	executeHaltCancelRefund := lo.CancelOrder(cross(cur), executeHaltedID)
	h.Eq(int64(1000), executeHaltCancelRefund)
	h.Eq(true, lo.GetOrder(executeHaltedID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))
	h.Eq(ownerInputBefore, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	h.Info("owner cancellation remains available during execute halt", "order_id", executeHaltedID, "refund", executeHaltCancelRefund, "owner_input_debit_after_refund", ownerInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size(), "owner_output_delta", bar.BalanceOf(alice)-ownerOutputBefore)
	h.PrintOrder(executeHaltedID)
	h.PrintEscrow()

	println("[SCENARIO] 2. A Limit withdrawal halt allows creation and keeper/admin fills but blocks cancellation and cleanup")

	withdrawInputBefore := foo.BalanceOf(alice)
	withdrawOutputBefore := bar.BalanceOf(alice)

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
	h.Eq(false, halt.IsHalted(halt.TargetLimit, halt.OperationExecute))
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawHaltedID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Info("withdraw-halt order created", "order_id", withdrawHaltedID, "making_amount", lo.GetOrder(withdrawHaltedID).MakingAmount(), "minimum_output", lo.GetOrder(withdrawHaltedID).TakingAmount(), "owner_input_debit", withdrawInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(withdrawHaltedID)

	h.Eq(withdrawInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	h.Eq(true, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawCreatedID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Info("withdrawal halt allows new order creation", "order_id", withdrawCreatedID, "second_order_input", lo.GetOrder(withdrawCreatedID).MakingAmount(), "owner_input_debit_total", withdrawInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(withdrawCreatedID)
	h.PrintEscrow()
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
	h.Info("withdrawal halt rejected cancel and cleanup", "order_id", withdrawHaltedID, "filled_input", lo.GetOrder(withdrawHaltedID).FilledInput(), "remaining_input", lo.GetOrder(withdrawHaltedID).RemainingInput(), "owner_input_debit", withdrawInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(withdrawHaltedID)
	h.PrintEscrow()

	testing.SetRealm(testing.NewUserRealm(keeperAddr))

	in, out := lo.ExecuteOrder(cross(cur), withdrawHaltedID, 200, routePath, "100")
	h.Eq(int64(200), in)
	h.Eq(int64(200), lo.GetOrder(withdrawHaltedID).FilledInput())
	h.Eq(int64(800), lo.GetOrder(withdrawHaltedID).RemainingInput())
	h.Eq(int64(900), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(withdrawOutputBefore+out, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawCreatedID)))

	testing.SetRealm(testing.NewUserRealm(admin))

	adminIn, adminOut := lo.ExecuteOrder(cross(cur), withdrawHaltedID, 200, routePath, "100")
	h.Eq(int64(200), adminIn)

	out += adminOut

	fee := h.FeeFor(out, lo.GetOrder(withdrawHaltedID).ExecutionFeeRate())
	h.Eq(int64(400), lo.GetOrder(withdrawHaltedID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(withdrawHaltedID).RemainingInput())
	h.Eq(int64(0), lo.GetOrder(withdrawHaltedID).RefundedInput())
	h.Eq(fee, lo.GetOrder(withdrawHaltedID).ExecutionFee())
	h.Eq(int64(700), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(withdrawOutputBefore+out-fee, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawCreatedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawCreatedID)))

	// Configuration and the implementation upgrade remain available while
	// withdrawals are halted; each order keeps its creation-time fee snapshot.
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	h.Eq(int64(400), lo.GetOrder(withdrawHaltedID).FilledInput())
	lo.SetExecutionFeeRate(cross(cur), 20)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	h.Eq(int64(20), lo.GetConfig().ExecutionFeeRate())
	h.Eq(int64(15), lo.GetOrder(withdrawHaltedID).ExecutionFeeRate())
	h.PrintConfig()
	h.Info("withdrawal halt permits keeper and admin fills", "order_id", withdrawHaltedID, "keeper_input", in, "keeper_gross_output", out-adminOut, "admin_input", adminIn, "admin_gross_output", adminOut, "cumulative_input", lo.GetOrder(withdrawHaltedID).FilledInput(), "cumulative_gross_output", out, "execution_fee", fee, "owner_net", bar.BalanceOf(alice)-withdrawOutputBefore, "remaining_input", lo.GetOrder(withdrawHaltedID).RemainingInput(), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(withdrawHaltedID)
	h.PrintEscrow()
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))

	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawCreatedRefund := lo.CancelOrder(cross(cur), withdrawCreatedID)
	h.Eq(int64(100), withdrawCreatedRefund)
	h.Eq(true, lo.GetOrder(withdrawCreatedID) == nil)
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(withdrawInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(int64(400), lo.GetOrder(withdrawHaltedID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(withdrawHaltedID).RemainingInput())
	h.Eq(fee, lo.GetOrder(withdrawHaltedID).ExecutionFee())
	h.Eq(int64(15), lo.GetOrder(withdrawHaltedID).ExecutionFeeRate())
	h.Eq(withdrawOutputBefore+out-fee, bar.BalanceOf(alice))

	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawRemainingRefund := lo.CancelOrder(cross(cur), withdrawHaltedID)
	h.Eq(int64(600), withdrawRemainingRefund)
	h.Eq(true, lo.GetOrder(withdrawHaltedID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(withdrawHaltedID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(withdrawInputBefore-400, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(withdrawOutputBefore+out-fee, bar.BalanceOf(alice))
	h.Info("owner cancellations after withdrawal recovery", "first_order_id", withdrawHaltedID, "remaining_refund", withdrawRemainingRefund, "second_order_id", withdrawCreatedID, "new_order_refund", withdrawCreatedRefund, "owner_input_debit_total", withdrawInputBefore-foo.BalanceOf(alice), "owner_net_output", bar.BalanceOf(alice)-withdrawOutputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(withdrawHaltedID)
	h.PrintOrder(withdrawCreatedID)
	h.PrintEscrow()

	println("[SCENARIO] 3. Global execute and withdrawal halts apply without an administrator bypass")

	globalInputBefore := foo.BalanceOf(alice)
	globalOutputBefore := bar.BalanceOf(alice)

	testing.SetRealm(testing.NewUserRealm(alice))

	expiringID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+300)
	refundableID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Info("global-halt orders created", "expiring_order_id", expiringID, "expiring_input", lo.GetOrder(expiringID).MakingAmount(), "refundable_order_id", refundableID, "refundable_input", lo.GetOrder(refundableID).MakingAmount(), "owner_input_debit", globalInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(expiringID)
	h.PrintOrder(refundableID)
	h.PrintEscrow()

	h.Eq(globalInputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, true)
	h.Eq(true, halt.IsHalted(halt.TargetAll, halt.OperationExecute))

	testing.SetRealm(testing.NewUserRealm(alice))

	globalCancelRefund := lo.CancelOrder(cross(cur), refundableID)
	h.Eq(int64(100), globalCancelRefund)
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
	h.Info("global execute halt blocks creation and execution but leaves cancellation available", "expiring_order_id", expiringID, "cancelled_order_id", refundableID, "cancellation_refund", globalCancelRefund, "filled_input", lo.GetOrder(expiringID).FilledInput(), "remaining_input", lo.GetOrder(expiringID).RemainingInput(), "new_order_absent", lo.GetOrder(refundableID+1) == nil, "owner_input_debit", globalInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(expiringID)
	h.PrintEscrow()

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
	h.Info("global withdrawal halt allows creation while expiry remains escrowed", "expired_order_id", expiringID, "new_order_id", withdrawAllowedID, "expired_status", lo.GetOrder(expiringID).Status(time.Now().Unix()), "expired_remaining_input", lo.GetOrder(expiringID).RemainingInput(), "owner_input_debit", globalInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(expiringID)
	h.PrintOrder(withdrawAllowedID)
	h.PrintEscrow()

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
	h.Info("global withdrawal halt blocks owner and public refunds", "expired_order_id", expiringID, "remaining_input", lo.GetOrder(expiringID).RemainingInput(), "refunded_input", lo.GetOrder(expiringID).RefundedInput(), "owner_input_debit", globalInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(expiringID)
	h.PrintEscrow()

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetAll, halt.OperationWithdraw))
	testing.SetRealm(testing.NewUserRealm(outsider))

	ownerBalanceBeforeRecovery := foo.BalanceOf(alice)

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
	h.Info("global withdrawal recovery cleanup", "expired_order_id", expiringID, "refunded_orders", expired, "refund_amount", foo.BalanceOf(alice)-ownerBalanceBeforeRecovery, "next_cursor", cursor, "owner_input_delta", foo.BalanceOf(alice)-globalInputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "surviving_order_id", withdrawAllowedID, "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(expiringID)
	h.PrintEscrow()
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawAllowedRefund := lo.CancelOrder(cross(cur), withdrawAllowedID)
	h.Eq(int64(100), withdrawAllowedRefund)
	h.Eq(true, lo.GetOrder(withdrawAllowedID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(globalInputBefore, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(globalOutputBefore, bar.BalanceOf(alice))
	h.Info("owner cancellation after global withdrawal recovery", "order_id", withdrawAllowedID, "refund", withdrawAllowedRefund, "owner_input_delta", foo.BalanceOf(alice)-globalInputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(withdrawAllowedID)
	h.PrintEscrow()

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
	h.Info("Limit order created during DCA halts", "order_id", dcaIsolationID, "making_amount", lo.GetOrder(dcaIsolationID).MakingAmount(), "execution_fee_rate_bps", lo.GetOrder(dcaIsolationID).ExecutionFeeRate(), "owner_input_debit", dcaIsolationInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(dcaIsolationID)
	h.PrintConfig()
	h.PrintEscrow()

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
	h.Info("Limit full fill remains available during DCA halts", "order_id", dcaIsolationID, "input", in, "gross_output", out, "execution_fee", dcaFee, "owner_net", bar.BalanceOf(alice)-dcaIsolationOutputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(dcaIsolationID)
	h.PrintEscrow()

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(false, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	h.Info("DCA halt targets cleared independently", "dca_execute_halted", halt.IsHalted(halt.TargetDCA, halt.OperationExecute), "dca_withdraw_halted", halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
}

// Output:
// [SCENARIO] 1. A Limit execute halt rejects new orders and keeper/admin fills but leaves owner cancellation available
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] execute-halt order created order_id=1 making_amount=1000 minimum_output=900 owner_input_debit=1000 input_escrow=1000 remaining_input=1000 live_global_index=1 live_owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] Limit execute halt enabled limit_execute_halted=true order_id=1 filled_input=0 remaining_input=1000 input_escrow=1000
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [INFO] owner cancellation remains available during execute halt order_id=1 refund=1000 owner_input_debit_after_refund=0 input_escrow=0 live_global_index=0 live_owner_index=0 owner_output_delta=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. A Limit withdrawal halt allows creation and keeper/admin fills but blocks cancellation and cleanup
// [INFO] withdraw-halt order created order_id=2 making_amount=1000 minimum_output=900 owner_input_debit=1000 input_escrow=1000 live_global_index=1 live_owner_index=1
// [INFO] order id=2 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] withdrawal halt allows new order creation order_id=3 second_order_input=100 owner_input_debit_total=1100 input_escrow=1100 live_global_index=2 live_owner_index=2
// [INFO] order id=3 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=100 taking=90 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=100 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=1100 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [INFO] withdrawal halt rejected cancel and cleanup order_id=2 filled_input=0 remaining_input=1000 owner_input_debit=1100 input_escrow=1100 live_global_index=2 live_owner_index=2
// [INFO] order id=2 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=1100 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] config executionFeeRate=20 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] withdrawal halt permits keeper and admin fills order_id=2 keeper_input=200 keeper_gross_output=198 admin_input=200 admin_gross_output=198 cumulative_input=400 cumulative_gross_output=396 execution_fee=0 owner_net=396 remaining_input=600 input_escrow=700 live_global_index=2 live_owner_index=2
// [INFO] order id=2 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=396 executionFee=0 ownerNet=396 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=700 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] owner cancellations after withdrawal recovery first_order_id=2 remaining_refund=600 second_order_id=3 new_order_refund=100 owner_input_debit_total=400 owner_net_output=396 input_escrow=0 live_global_index=0 live_owner_index=0
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] order id=3 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Global execute and withdrawal halts apply without an administrator bypass
// [INFO] global-halt orders created expiring_order_id=4 expiring_input=1000 refundable_order_id=5 refundable_input=100 owner_input_debit=1100 input_escrow=1100 live_global_index=2 live_owner_index=2
// [INFO] order id=4 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=20 expiresAt=1234568190 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] order id=5 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=100 taking=90 slippageBps=0 executionFeeRate=20 expiresAt=1234571490 filled=0 refunded=0 remaining=100 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=1100 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [INFO] global execute halt blocks creation and execution but leaves cancellation available expiring_order_id=4 cancelled_order_id=5 cancellation_refund=100 filled_input=0 remaining_input=1000 new_order_absent=true owner_input_debit=1000 input_escrow=1000 live_global_index=1 live_owner_index=1
// [INFO] order id=4 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=20 expiresAt=1234568190 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] global withdrawal halt allows creation while expiry remains escrowed expired_order_id=4 new_order_id=6 expired_status=EXPIRED expired_remaining_input=1000 owner_input_debit=1100 input_escrow=1100 live_global_index=2 live_owner_index=2
// [INFO] order id=4 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=EXPIRED making=1000 taking=900 slippageBps=0 executionFeeRate=20 expiresAt=1234568190 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] order id=6 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=100 taking=90 slippageBps=0 executionFeeRate=20 expiresAt=1234571795 filled=0 refunded=0 remaining=100 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=1100 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-027]"
// [INFO] global withdrawal halt blocks owner and public refunds expired_order_id=4 remaining_input=1000 refunded_input=0 owner_input_debit=1100 input_escrow=1100 live_global_index=2 live_owner_index=2
// [INFO] order id=4 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=EXPIRED making=1000 taking=900 slippageBps=0 executionFeeRate=20 expiresAt=1234568190 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=1100 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] global withdrawal recovery cleanup expired_order_id=4 refunded_orders=1 refund_amount=1000 next_cursor=0 owner_input_delta=-100 input_escrow=100 surviving_order_id=6 live_global_index=1 live_owner_index=1
// [INFO] order id=4 status=removed globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=100 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] owner cancellation after global withdrawal recovery order_id=6 refund=100 owner_input_delta=0 input_escrow=0 live_global_index=0 live_owner_index=0
// [INFO] order id=6 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. DCA-specific execute and withdrawal halts do not affect Limit orders
// [INFO] Limit order created during DCA halts order_id=7 making_amount=1000 execution_fee_rate_bps=20 owner_input_debit=1000 input_escrow=1000 live_global_index=1 live_owner_index=1
// [INFO] order id=7 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=20 expiresAt=1234571795 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] config executionFeeRate=20 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] Limit full fill remains available during DCA halts order_id=7 input=1000 gross_output=997 execution_fee=1 owner_net=996 input_escrow=0 live_global_index=0 live_owner_index=0
// [INFO] order id=7 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] DCA halt targets cleared independently dca_execute_halted=false dca_withdraw_halted=false
