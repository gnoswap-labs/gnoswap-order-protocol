// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	"gno.land/p/gnoswap/order/access/manager/v0"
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

	println("[SCENARIO] 1. Create an open Limit order before changing keeper target access")

	ownerOutputBefore := bar.BalanceOf(alice)
	ownerInputBefore := foo.BalanceOf(alice)
	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	executionFeeRate := lo.GetOrder(id).ExecutionFeeRate()
	h.Eq(int64(15), executionFeeRate)
	h.Info("open Limit order created", "order_id", id, "making_amount", lo.GetOrder(id).MakingAmount(), "minimum_output", lo.GetOrder(id).TakingAmount(), "execution_fee_rate_bps", executionFeeRate, "owner_input_debit", ownerInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "remaining_input", lo.GetOrder(id).RemainingInput(), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 2. The granted Limit keeper establishes the order's partial fill")

	// Establish the same existing partial order before changing target policy.
	testing.SetRealm(testing.NewUserRealm(bob))

	in1, out1 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	in2, out2 := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")

	h.Eq(int64(200), in1)
	h.Eq(int64(200), in2)

	gross := out1 + out2
	h.Eq(ownerOutputBefore+gross-gross*executionFeeRate/10000, bar.BalanceOf(alice))
	h.Info("initial keeper partial fills", "order_id", id, "first_input", in1, "first_gross_output", out1, "second_input", in2, "second_gross_output", out2, "cumulative_input", lo.GetOrder(id).FilledInput(), "cumulative_gross_output", gross, "owner_net", bar.BalanceOf(alice)-ownerOutputBefore, "remaining_input", lo.GetOrder(id).RemainingInput(), "input_escrow", foo.BalanceOf(lo.Address()), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 3. A closed target rejects the public selector without changing the order")
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, true)
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, manager.PublicRole)
	testing.SetRealm(testing.NewUserRealm(outsider))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() { lo.ExecuteOrder(cross(cur), id, 100, routePath, "100") })
	h.Eq(int64(400), lo.GetOrder(id).FilledInput())
	h.Eq(int64(600), lo.GetOrder(id).RemainingInput())
	h.Eq(ownerOutputBefore+gross-gross*executionFeeRate/10000, bar.BalanceOf(alice))
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Info("closed-target rejection preserved order state", "order_id", id, "filled_input", lo.GetOrder(id).FilledInput(), "remaining_input", lo.GetOrder(id).RemainingInput(), "owner_net_to_date", bar.BalanceOf(alice)-ownerOutputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 4. Reopening the target permits another public partial fill")
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, false)
	testing.SetRealm(testing.NewUserRealm(outsider))

	in3, out3 := lo.ExecuteOrder(cross(cur), id, 100, routePath, "100")
	h.Eq(int64(100), in3)

	gross += out3
	h.Eq(ownerOutputBefore+gross-gross*executionFeeRate/10000, bar.BalanceOf(alice))

	orderSnapshot := *lo.GetOrder(id)
	h.Eq(plimit.OrderStatusPartiallyFilled, orderSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(500), orderSnapshot.FilledInput())
	h.Eq(executionFeeRate, orderSnapshot.ExecutionFeeRate())
	h.Info("public fill after reopening", "order_id", id, "input", in3, "gross_output", out3, "execution_fee_rate_bps", orderSnapshot.ExecutionFeeRate(), "cumulative_input", orderSnapshot.FilledInput(), "cumulative_gross_output", orderSnapshot.GrossOutput(), "owner_net", bar.BalanceOf(alice)-ownerOutputBefore, "remaining_input", orderSnapshot.RemainingInput(), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Create an open Limit order before changing keeper target access
// [INFO] open Limit order created order_id=1 making_amount=1000 minimum_output=900 execution_fee_rate_bps=15 owner_input_debit=1000 input_escrow=1000 remaining_input=1000 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. The granted Limit keeper establishes the order's partial fill
// [INFO] initial keeper partial fills order_id=1 first_input=200 first_gross_output=198 second_input=200 second_gross_output=198 cumulative_input=400 cumulative_gross_output=396 owner_net=396 remaining_input=600 input_escrow=600 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=396 executionFee=0 ownerNet=396 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. A closed target rejects the public selector without changing the order
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] closed-target rejection preserved order state order_id=1 filled_input=400 remaining_input=600 owner_net_to_date=396 input_escrow=600 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=396 executionFee=0 ownerNet=396 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. Reopening the target permits another public partial fill
// [INFO] public fill after reopening order_id=1 input=100 gross_output=98 execution_fee_rate_bps=15 cumulative_input=500 cumulative_gross_output=494 owner_net=494 remaining_input=500 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=500 refunded=0 remaining=500 gross=494 executionFee=0 ownerNet=494 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=500 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
