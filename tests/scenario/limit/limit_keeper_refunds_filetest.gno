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

	println("[SCENARIO] 1. Create an order and partially fill it before closing Limit execution")

	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	executionFeeRate := lo.GetOrder(id).ExecutionFeeRate()
	h.Info("owner order created", "order_id", id, "making_amount", lo.GetOrder(id).MakingAmount(), "minimum_output", lo.GetOrder(id).TakingAmount(), "execution_fee_rate_bps", executionFeeRate, "owner_input_debit", ownerInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "remaining_input", lo.GetOrder(id).RemainingInput())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 2. Keeper fills 500 input before the execution target closes")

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
	h.Info("partial fill before execution closure", "order_id", id, "first_input", in1, "first_gross_output", out1, "second_input", in2, "second_gross_output", out2, "third_input", in3, "third_gross_output", out3, "filled_input", orderSnapshot.FilledInput(), "remaining_input", orderSnapshot.RemainingInput(), "cumulative_gross_output", gross, "owner_net", bar.BalanceOf(alice)-ownerOutputBefore)
	h.PrintOrder(id)
	h.PrintEscrow()

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, true)
	println("[SCENARIO] 3. Owner cancellation refunds the remaining input while execution is closed")
	testing.SetRealm(testing.NewUserRealm(alice))

	ownerCancelRefund := lo.CancelOrder(cross(cur), id)
	h.Eq(int64(500), ownerCancelRefund)
	h.Eq(ownerInputBefore-500, foo.BalanceOf(alice))
	h.Eq(true, lo.GetOrder(id) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, id)))
	h.Eq(int64(500), orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(int64(500), orderSnapshot.RemainingInput())
	h.Info("owner cancellation during execution closure", "order_id", id, "refund", ownerCancelRefund, "owner_input_debit_after_refund", ownerInputBefore-foo.BalanceOf(alice), "owner_input_delta_from_start", foo.BalanceOf(alice)-ownerInputBefore, "filled_input", orderSnapshot.FilledInput(), "remaining_input_snapshot", orderSnapshot.RemainingInput(), "input_escrow", foo.BalanceOf(lo.Address()), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size(), "owner_output_net", bar.BalanceOf(alice)-ownerOutputBefore)
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 4. Public expiry cleanup refunds a later order while execution remains closed")

	expiredID := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+300)
	h.Info("expired cleanup order created", "order_id", expiredID, "making_amount", lo.GetOrder(expiredID).MakingAmount(), "expires_at", lo.GetOrder(expiredID).ExpiresAt(), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(expiredID)
	h.PrintEscrow()
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SkipHeights(61)

	expiredSnapshot := *lo.GetOrder(expiredID)
	h.Eq(plimit.OrderStatusExpired, expiredSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(0), expiredSnapshot.RefundedInput())
	h.Eq(int64(1000), expiredSnapshot.RemainingInput())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiredID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiredID)))
	testing.SetRealm(testing.NewUserRealm(outsider))
	h.PrintOrder(expiredID)

	expiryOwnerBalanceBeforeCleanup := foo.BalanceOf(alice)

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
	h.Info("public cleanup during execution closure", "order_id", expiredID, "refund_amount", foo.BalanceOf(alice)-expiryOwnerBalanceBeforeCleanup, "refunded_orders", expired, "next_cursor", cursor, "owner_input_delta_from_start", foo.BalanceOf(alice)-ownerInputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "remaining_live_global_index", lo.GetOrders().Size(), "remaining_live_owner_index", lo.GetOrdersByOwner().Size(), "prior_cancelled_order_filled", orderSnapshot.FilledInput(), "prior_cancelled_order_remaining_snapshot", orderSnapshot.RemainingInput())
	h.PrintOrder(expiredID)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Create an order and partially fill it before closing Limit execution
// [INFO] owner order created order_id=1 making_amount=1000 minimum_output=900 execution_fee_rate_bps=15 owner_input_debit=1000 input_escrow=1000 remaining_input=1000
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Keeper fills 500 input before the execution target closes
// [INFO] partial fill before execution closure order_id=1 first_input=200 first_gross_output=198 second_input=200 second_gross_output=198 third_input=100 third_gross_output=98 filled_input=500 remaining_input=500 cumulative_gross_output=494 owner_net=494
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=500 refunded=0 remaining=500 gross=494 executionFee=0 ownerNet=494 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=500 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Owner cancellation refunds the remaining input while execution is closed
// [INFO] owner cancellation during execution closure order_id=1 refund=500 owner_input_debit_after_refund=500 owner_input_delta_from_start=-500 filled_input=500 remaining_input_snapshot=500 input_escrow=0 global_index=0 owner_index=0 owner_output_net=494
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. Public expiry cleanup refunds a later order while execution remains closed
// [INFO] expired cleanup order created order_id=2 making_amount=1000 expires_at=1234568190 input_escrow=1000 live_global_index=1 live_owner_index=1
// [INFO] order id=2 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234568190 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] order id=2 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=EXPIRED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234568190 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] public cleanup during execution closure order_id=2 refund_amount=1000 refunded_orders=1 next_cursor=0 owner_input_delta_from_start=-500 input_escrow=0 remaining_live_global_index=0 remaining_live_owner_index=0 prior_cancelled_order_filled=500 prior_cancelled_order_remaining_snapshot=500
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
