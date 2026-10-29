// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	aliceAddr       = testutils.TestAddress("invalid-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	bobAddr         = testutils.TestAddress("invalid-bob")
	bobRealm        = testing.NewUserRealm(bobAddr)
	keeperAddr      = testutils.TestAddress("invalid-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, fooPath, bobAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, bobAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "10000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] 1. Create two open orders before the keeper submits invalid fill sizes")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	aliceOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore := foo.BalanceOf(bobAddr)
	bobBarBefore := bar.BalanceOf(bobAddr)
	bobOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(uint64(1), aliceOrderID)
	h.Eq(uint64(2), bobOrderID)
	h.Info("two open orders created", "alice_order_id", aliceOrderID, "bob_order_id", bobOrderID, "making_amount_each", lo.GetOrder(aliceOrderID).MakingAmount(), "alice_input_debit", aliceFooBefore-foo.BalanceOf(aliceAddr), "bob_input_debit", bobFooBefore-foo.BalanceOf(bobAddr), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(aliceOrderID)
	h.PrintOrder(bobOrderID)
	h.PrintEscrow()
	println("[SCENARIO] 2. Keeper attempts zero-input and over-remaining fills")
	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	escrowBeforeInvalid := foo.BalanceOf(lo.Address())
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	outputEscrowBefore := bar.BalanceOf(lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), aliceOrderID, 0, routeArr, "100")
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), aliceOrderID, 1001, routeArr, "100")
	})
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	h.Eq(aliceBarBefore, bar.BalanceOf(aliceAddr))
	h.Eq(bobBarBefore, bar.BalanceOf(bobAddr))
	h.Eq(protocolFeeBarBefore, bar.BalanceOf(protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(escrowBeforeInvalid, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetOrder(aliceOrderID).FilledInput())
	h.Eq(int64(0), lo.GetOrder(bobOrderID).FilledInput())
	println("[SCENARIO] 3. Confirm rejected fills left both orders and all balances unchanged")
	h.Info("invalid fills preserved both open orders", "zero_input_attempt", int64(0), "oversized_input_attempt", int64(1001), "alice_order_id", aliceOrderID, "alice_filled_input", lo.GetOrder(aliceOrderID).FilledInput(), "alice_remaining_input", lo.GetOrder(aliceOrderID).RemainingInput(), "alice_output_delta", bar.BalanceOf(aliceAddr)-aliceBarBefore, "bob_order_id", bobOrderID, "bob_filled_input", lo.GetOrder(bobOrderID).FilledInput(), "bob_remaining_input", lo.GetOrder(bobOrderID).RemainingInput(), "bob_output_delta", bar.BalanceOf(bobAddr)-bobBarBefore, "input_escrow_delta", foo.BalanceOf(lo.Address())-escrowBeforeInvalid, "output_escrow_delta", bar.BalanceOf(lo.Address())-outputEscrowBefore, "protocol_fee_delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore, "keeper_output_delta", bar.BalanceOf(keeperAddr)-keeperBarBefore, "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(aliceOrderID)
	h.PrintOrder(bobOrderID)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Create two open orders before the keeper submits invalid fill sizes
// [INFO] two open orders created alice_order_id=1 bob_order_id=2 making_amount_each=1000 alice_input_debit=1000 bob_input_debit=1000 input_escrow=2000 live_global_index=2 live_owner_index=2
// [INFO] order id=1 owner=g1d9h8vctvd9jz6ctvd93k2h6lta047h6lgjqp6p pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] order id=2 owner=g1d9h8vctvd9jz6cn0vf047h6lta047h6ljfvcqv pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=2000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Keeper attempts zero-input and over-remaining fills
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-014]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-014]"
// [SCENARIO] 3. Confirm rejected fills left both orders and all balances unchanged
// [INFO] invalid fills preserved both open orders zero_input_attempt=0 oversized_input_attempt=1001 alice_order_id=1 alice_filled_input=0 alice_remaining_input=1000 alice_output_delta=0 bob_order_id=2 bob_filled_input=0 bob_remaining_input=1000 bob_output_delta=0 input_escrow_delta=0 output_escrow_delta=0 protocol_fee_delta=0 keeper_output_delta=0 live_global_index=2 live_owner_index=2
// [INFO] order id=1 owner=g1d9h8vctvd9jz6ctvd93k2h6lta047h6lgjqp6p pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] order id=2 owner=g1d9h8vctvd9jz6cn0vf047h6lta047h6ljfvcqv pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=2000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
