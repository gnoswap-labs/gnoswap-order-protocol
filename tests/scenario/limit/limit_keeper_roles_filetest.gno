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
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)
	println("[SCENARIO] 1. Create a 1000 FOO order with no authorized Limit keeper")

	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)
	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	executionFeeRate := lo.GetOrder(id).ExecutionFeeRate()
	h.Info("Limit order created", "order_id", id, "making_amount", lo.GetOrder(id).MakingAmount(), "minimum_output", lo.GetOrder(id).TakingAmount(), "execution_fee_rate_bps", executionFeeRate, "owner_input_debit", ownerInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "remaining_input", lo.GetOrder(id).RemainingInput())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 2. Ungranted and DCA-only callers are rejected without moving escrow")

	// Neither an arbitrary account nor a DCA-only keeper may execute the order.
	testing.SetRealm(testing.NewUserRealm(bob))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() { lo.ExecuteOrder(cross(cur), id, 200, routePath, "100") })
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() { lo.ExecuteOrder(cross(cur), id, 200, routePath, "100") })
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetOrder(id).FilledInput())
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	h.Info("unauthorized keeper attempts preserved order state", "order_id", id, "filled_input", lo.GetOrder(id).FilledInput(), "remaining_input", lo.GetOrder(id).RemainingInput(), "owner_input_debit", ownerInputBefore-foo.BalanceOf(alice), "input_escrow", foo.BalanceOf(lo.Address()), "owner_output_delta", bar.BalanceOf(alice)-ownerOutputBefore, "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 3. Granting the Limit keeper role permits a partial fill")
	// Granting the Limit role permits execution; revoking it blocks later fills.
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	testing.SetRealm(testing.NewUserRealm(bob))

	in, out := lo.ExecuteOrder(cross(cur), id, 200, routePath, "100")
	h.Eq(int64(200), in)
	h.Eq(ownerOutputBefore+out-out*executionFeeRate/10000, bar.BalanceOf(alice))
	h.Info("granted Limit keeper fill", "order_id", id, "input", in, "gross_output", out, "execution_fee", h.FeeFor(out, executionFeeRate), "owner_net", bar.BalanceOf(alice)-ownerOutputBefore, "filled_input", lo.GetOrder(id).FilledInput(), "remaining_input", lo.GetOrder(id).RemainingInput(), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()

	println("[SCENARIO] 4. Revoking the role rejects later fills while preserving prior settlement")
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() { lo.ExecuteOrder(cross(cur), id, 200, routePath, "100") })
	h.Eq(int64(200), lo.GetOrder(id).FilledInput())
	h.Eq(int64(800), lo.GetOrder(id).RemainingInput())
	h.Eq(int64(800), foo.BalanceOf(lo.Address()))
	h.Eq(ownerOutputBefore+out-out*executionFeeRate/10000, bar.BalanceOf(alice))
	h.Info("revoked keeper attempt preserved prior fill", "order_id", id, "filled_input", lo.GetOrder(id).FilledInput(), "remaining_input", lo.GetOrder(id).RemainingInput(), "owner_input_debit", ownerInputBefore-foo.BalanceOf(alice), "owner_net", bar.BalanceOf(alice)-ownerOutputBefore, "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Create a 1000 FOO order with no authorized Limit keeper
// [INFO] Limit order created order_id=1 making_amount=1000 minimum_output=900 execution_fee_rate_bps=15 owner_input_debit=1000 input_escrow=1000 remaining_input=1000
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Ungranted and DCA-only callers are rejected without moving escrow
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-026]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] unauthorized keeper attempts preserved order state order_id=1 filled_input=0 remaining_input=1000 owner_input_debit=1000 input_escrow=1000 owner_output_delta=0 live_global_index=1 live_owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Granting the Limit keeper role permits a partial fill
// [INFO] granted Limit keeper fill order_id=1 input=200 gross_output=198 execution_fee=0 owner_net=198 filled_input=200 remaining_input=800 input_escrow=800 live_global_index=1 live_owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=200 refunded=0 remaining=800 gross=198 executionFee=0 ownerNet=198 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=800 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. Revoking the role rejects later fills while preserving prior settlement
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] revoked keeper attempt preserved prior fill order_id=1 filled_input=200 remaining_input=800 owner_input_debit=1000 owner_net=198 input_escrow=800 live_global_index=1 live_owner_index=1
// [INFO] order id=1 owner=g1d35k66t594hhwmn9wf047h6lta047h6len5xng pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=200 refunded=0 remaining=800 gross=198 executionFee=0 ownerNet=198 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=800 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
