// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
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

	println("[SCENARIO] 1. Create an order under the original Limit keeper mapping")

	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)
	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	executionFeeRate := lo.GetOrder(id).ExecutionFeeRate()
	h.Info("Limit order created", "order_id", id, "making_amount", lo.GetOrder(id).MakingAmount(), "minimum_output", lo.GetOrder(id).TakingAmount(), "execution_fee_rate_bps", executionFeeRate, "owner_input_debit", ownerInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "remaining_input", lo.GetOrder(id).RemainingInput())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 2. The original keeper role fills part of the existing order")

	// A fill under the original selector role remains part of the same order.
	testing.SetRealm(testing.NewUserRealm(bob))

	in1, out1 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	h.Eq(int64(200), in1)
	h.Eq(ownerOutputBefore+out1-out1*executionFeeRate/10000, bar.BalanceOf(alice))
	h.Info("original keeper partial fill", "order_id", id, "input", in1, "gross_output", out1, "cumulative_filled_input", lo.GetOrder(id).FilledInput(), "remaining_input", lo.GetOrder(id).RemainingInput(), "owner_net", bar.BalanceOf(alice)-ownerOutputBefore)
	h.PrintOrder(id)
	h.PrintEscrow()

	// Remapping the selector makes the old Limit role insufficient while the
	// backup role can continue execution without changing order terms.
	println("[SCENARIO] 3. Remapping the selector rejects the old role before backup-role fills")
	testing.SetRealm(testing.NewUserRealm(admin))

	backup := keeper.AddRole(cross(cur), "LIMIT_BACKUP_KEEPER")
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, backup)
	keeper.GrantRole(cross(cur), backup, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() { lo.ExecuteOrder(cross(cur), id, 200, routePath, "100") })
	h.Eq(int64(200), lo.GetOrder(id).FilledInput())
	h.Eq(ownerOutputBefore+out1-out1*executionFeeRate/10000, bar.BalanceOf(alice))
	h.Info("old role rejected after selector remap", "order_id", id, "filled_input", lo.GetOrder(id).FilledInput(), "remaining_input", lo.GetOrder(id).RemainingInput(), "owner_net", bar.BalanceOf(alice)-ownerOutputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()
	testing.SetRealm(testing.NewUserRealm(bob))

	println("[SCENARIO] 4. The remapped backup role continues filling the same order")

	in2, out2 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	h.Eq(int64(200), in2)

	gross := out1 + out2

	h.Eq(int64(400), lo.GetOrder(id).FilledInput())
	h.Eq(ownerOutputBefore+gross-gross*executionFeeRate/10000, bar.BalanceOf(alice))
	h.Info("backup-role repeated fill", "order_id", id, "first_fill_input", in1, "second_fill_input", in2, "cumulative_input", lo.GetOrder(id).FilledInput(), "cumulative_gross_output", gross, "cumulative_execution_fee", h.FeeFor(gross, executionFeeRate), "owner_net", bar.BalanceOf(alice)-ownerOutputBefore, "remaining_input", lo.GetOrder(id).RemainingInput(), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Create an order under the original Limit keeper mapping
// [INFO] Limit order created order_id=1 making_amount=1000 minimum_output=900 execution_fee_rate_bps=15 owner_input_debit=1000 input_escrow=1000 remaining_input=1000
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. The original keeper role fills part of the existing order
// [INFO] original keeper partial fill order_id=1 input=200 gross_output=198 cumulative_filled_input=200 remaining_input=800 owner_net=198
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=200 refunded=0 remaining=800 gross=198 executionFee=0 ownerNet=198 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=800 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Remapping the selector rejects the old role before backup-role fills
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] old role rejected after selector remap order_id=1 filled_input=200 remaining_input=800 owner_net=198 input_escrow=800 live_global_index=1 live_owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=200 refunded=0 remaining=800 gross=198 executionFee=0 ownerNet=198 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=800 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. The remapped backup role continues filling the same order
// [INFO] backup-role repeated fill order_id=1 first_fill_input=200 second_fill_input=200 cumulative_input=400 cumulative_gross_output=396 cumulative_execution_fee=0 owner_net=396 remaining_input=600 live_global_index=1 live_owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=396 executionFee=0 ownerNet=396 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
