// PKGPATH: gno.land/r/demo/main

// DCA order - keeper-only rounds. From deployment ExecuteGroup is assigned to
// the DCA keeper role: any caller without it, the admin and the order owner
// included, fails with [GNOSWAP-ORDER-DCA-016] and changes nothing. A
// granted keeper runs the round but earns no tokens in either token: the
// round forwards the execution fee earlier payouts left pending to
// protocol_fee, and the owners' claims, not the round, charge it. (A
// keeper's reward is
// the storage deposit refunded when it releases execution logs, checked
// on a node in tests/integration/testdata/dca_keeper_rounds_on_node.txtar.)
// Revoking, granting, and making rounds public move who may run the round.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	manager "gno.land/p/gnoswap/order/access/manager/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob                 runtime.Realm
	keeperA, keeperB, stranger runtime.Realm

	aliceOrder, bobOrder *h.Order
)

func main(cur realm) {
	setup(cur)
	rejectEveryoneBeforeAGrant(cur)
	runAsGrantedKeeperA(cur)
	moveTheRoleToKeeperB(cur)
	earnNothingAtTheMaximumRate(cur)
	makeRoundsPublic(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.SetupFaucet(0, cur) // no keeper granted yet
	h.CreatePool(0, cur, h.Fee500)
	h.Mint(0, cur, h.Fee500, "10000000", -10000, 10000)

	alice = h.User("alice")
	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 12_345, 6)
	h.SkipToNext(groupID)

	keeperA, keeperB, stranger = h.User("keeperA"), h.User("keeperB"), h.User("stranger")

	println()
}

func rejectEveryoneBeforeAGrant(cur realm) {
	println("[SCENARIO] 1. Rounds are keeper-only from deployment; nobody holds the role yet")

	role := keeper.GetTargetFunctionRole(keeper.DCATarget, keeper.SelectorExecuteGroup).Uint64()
	h.Eq(keeper.DCAKeeperRole.Uint64(), role)
	h.Info(ufmt.Sprintf("GetTargetFunctionRole of DCA ExecuteGroup: role %d (DCAKeeperRole)", role))
	rejected(cur, keeperA, keeperB, stranger, alice, h.AdminRealm)
	println()
}

func runAsGrantedKeeperA(cur realm) {
	println("[SCENARIO] 2. Keeper A is granted and runs the round; A earns nothing")
	testing.SetRealm(h.AdminRealm)
	h.GrantKeeper(0, cur, keeperA.Address())
	rejected(cur, keeperB, stranger, alice)
	run(cur, keeperA)

	// Alice's claim charges her 15 bps fee and keeps it pending.
	claim(cur, alice, aliceOrder)
	println()
}

func moveTheRoleToKeeperB(cur realm) {
	println("[SCENARIO] 3. Keeper A revoked, keeper B granted: only B runs the round")
	testing.SetRealm(h.AdminRealm)
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, keeperA.Address())
	h.Info("RevokeRole DCAKeeperRole from keeperA by admin")
	h.GrantKeeper(0, cur, keeperB.Address())
	h.SkipToNext(groupID)
	rejected(cur, keeperA, stranger)
	run(cur, keeperB) // forwards alice's pending fee to protocol_fee, not to B
	claim(cur, alice, aliceOrder)
	println()
}

func earnNothingAtTheMaximumRate(cur realm) {
	println("[SCENARIO] 4. At the 10% maximum rate the keeper still earns nothing")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 1000)

	// The rate binds only new orders: bob's order snapshots 10% and raises
	// the group's maximum rate; alice's order keeps 15 bps.
	bob = h.User("bob")
	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 12_345, 2)
	h.Eq(int64(1000), bobOrder.Rate)
	h.Eq(int64(15), aliceOrder.Rate)
	h.Eq(int64(1000), h.ModelGroup(groupID).MaxRate())

	h.SkipToNext(groupID)
	run(cur, keeperB)
	claim(cur, alice, aliceOrder)
	claim(cur, bob, bobOrder) // charges 10% and keeps it pending
	println()
}

func makeRoundsPublic(cur realm) {
	println("[SCENARIO] 5. Rounds made public: anyone runs the round")
	testing.SetRealm(h.AdminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	h.Info("SetTargetFunctionRole of DCA ExecuteGroup to PublicRole by admin")
	h.SkipToNext(groupID)
	run(cur, stranger) // forwards bob's 10% fee and alice's 15 bps fee

	for _, k := range []runtime.Realm{keeperA, keeperB, stranger} {
		h.Eq(int64(0), h.BalanceOf(h.FooPath, k.Address()))
		h.Eq(int64(0), h.BalanceOf(h.BarPath, k.Address()))
	}

	h.Info("keeperA, keeperB, and stranger hold 0 FOO and 0 BAR")
	h.Ok(h.TotalForwarded(h.BarPath) > 0, "rounds must have forwarded execution fees")
	h.Eq(h.TotalForwarded(h.BarPath), h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Info(ufmt.Sprintf("protocol_fee holds %d BAR, every execution fee the rounds forwarded", h.TotalForwarded(h.BarPath)))
	println()
}

// rejected checks that each caller is refused the round and nothing moves.
func rejected(cur realm, callers ...runtime.Realm) {
	for _, caller := range callers {
		testing.SetRealm(caller)

		foo := h.BalanceOf(h.FooPath, caller.Address())
		bar := h.BalanceOf(h.BarPath, caller.Address())

		h.Info("ExecuteGroup FOO>BAR:60:0 by " + h.Name(caller.Address()))
		h.Aborts("[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper", func() {
			dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
		})
		h.Eq(foo, h.BalanceOf(h.FooPath, caller.Address()))
		h.Eq(bar, h.BalanceOf(h.BarPath, caller.Address()))
		h.CheckAll()
	}
}

// run executes the round as caller: the caller's balances do not move and
// protocol_fee receives the execution fee earlier payouts left pending.
func run(cur realm, caller runtime.Realm) {
	testing.SetRealm(caller)

	foo := h.BalanceOf(h.FooPath, caller.Address())
	bar := h.BalanceOf(h.BarPath, caller.Address())
	pf := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	pending := h.PendingExecutionFee(h.BarPath)
	r := h.Quote(groupID)

	h.Execute(0, cur, groupID)
	h.Eq(foo, h.BalanceOf(h.FooPath, caller.Address()))
	h.Eq(bar, h.BalanceOf(h.BarPath, caller.Address()))
	h.Eq(pf+pending, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(int64(0), h.PendingExecutionFee(h.BarPath))
	h.Info(ufmt.Sprintf("Round %d by %s: swap out %d BAR credited to the orders; pending execution fee %d BAR went to protocol_fee; %s earned 0",
		h.ModelGroup(groupID).Round, h.Name(caller.Address()), r.SwapOut, pending, h.Name(caller.Address())))
}

// claim pays an order as its owner; the claim charges the order's
// execution fee and keeps it pending for the next round.
func claim(cur realm, owner runtime.Realm, o *h.Order) {
	testing.SetRealm(owner)

	pending := h.PendingExecutionFee(h.BarPath)
	fee := o.Fee
	h.Claim(0, cur, o)
	h.Ok(o.Fee > fee, "the claim must charge an execution fee")
	h.Eq(pending+o.Fee-fee, h.PendingExecutionFee(h.BarPath))
}

// Output:
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 12345 FOO per round, 6 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-6, deposit 74070 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 74070 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. Rounds are keeper-only from deployment; nobody holds the role yet
// [INFO] GetTargetFunctionRole of DCA ExecuteGroup: role 1 (DCAKeeperRole)
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperA
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperB
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by stranger
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by alice
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
//
// [SCENARIO] 2. Keeper A is granted and runs the round; A earns nothing
// [INFO] GrantRole DCAKeeperRole to keeperA
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperB
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by stranger
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by alice
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperA
//     input   : expectedAmountIn 12345, amountOutMin 12332
//     round   : 1, sold 12345 FOO, swap out 12332 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 12332 BAR before their execution fees, next round at 1234567980
//     escrow  : 61725 FOO, 12332 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1 by keeperA: swap out 12332 BAR credited to the orders; pending execution fee 0 BAR went to protocol_fee; keeperA earned 0
// [INFO] Claim order #1 by alice
//     paid    : 12313 BAR to alice, 12313 BAR claimed in total, execution fee 18 BAR at 15 bps, active
//     logs    : rounds 1-3, 4-6
//     escrow  : 61725 FOO, 19 BAR, pending execution fee 0 FOO / 18 BAR
//
// [SCENARIO] 3. Keeper A revoked, keeper B granted: only B runs the round
// [INFO] RevokeRole DCAKeeperRole from keeperA by admin
// [INFO] GrantRole DCAKeeperRole to keeperB
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperA
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by stranger
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016] caller is not an authorized keeper"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperB
//     input   : expectedAmountIn 12345, amountOutMin 12320
//     round   : 2, sold 12345 FOO, swap out 12320 BAR, max order fee rate 15 bps, pending execution fee forwarded 18 BAR
//     orders  : receive 12320 BAR before their execution fees, next round at 1234568040
//     escrow  : 49380 FOO, 12321 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2 by keeperB: swap out 12320 BAR credited to the orders; pending execution fee 18 BAR went to protocol_fee; keeperB earned 0
// [INFO] Claim order #1 by alice
//     paid    : 12301 BAR to alice, 24614 BAR claimed in total, execution fee 36 BAR at 15 bps, active
//     logs    : rounds 1-3, 4-6
//     escrow  : 49380 FOO, 20 BAR, pending execution fee 0 FOO / 18 BAR
//
// [SCENARIO] 4. At the 10% maximum rate the keeper still earns nothing
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 12345 FOO per round, 2 rounds, execution fee 1000 bps
//     order   : #2 in FOO>BAR:60:0, rounds 3-4, deposit 24690 FOO, next round at 1234568040
//     logs    : rounds 3-4
//     escrow  : 74070 FOO, 20 BAR, pending execution fee 0 FOO / 18 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperB
//     input   : expectedAmountIn 24690, amountOutMin 24605
//     round   : 3, sold 24690 FOO, swap out 24605 BAR, max order fee rate 1000 bps, pending execution fee forwarded 18 BAR
//     orders  : receive 24605 BAR before their execution fees, next round at 1234568100
//     escrow  : 49380 FOO, 24607 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3 by keeperB: swap out 24605 BAR credited to the orders; pending execution fee 18 BAR went to protocol_fee; keeperB earned 0
// [INFO] Claim order #1 by alice
//     paid    : 12283 BAR to alice, 36897 BAR claimed in total, execution fee 55 BAR at 15 bps, active
//     logs    : rounds 4-6
//     escrow  : 49380 FOO, 12324 BAR, pending execution fee 0 FOO / 19 BAR
// [INFO] Claim order #2 by bob
//     paid    : 11072 BAR to bob, 11072 BAR claimed in total, execution fee 1230 BAR at 1000 bps, active
//     logs    : rounds 3-4
//     escrow  : 49380 FOO, 1252 BAR, pending execution fee 0 FOO / 1249 BAR
//
// [SCENARIO] 5. Rounds made public: anyone runs the round
// [INFO] SetTargetFunctionRole of DCA ExecuteGroup to PublicRole by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by stranger
//     input   : expectedAmountIn 24690, amountOutMin 24557
//     round   : 4, sold 24690 FOO, swap out 24557 BAR, max order fee rate 1000 bps, pending execution fee forwarded 1249 BAR
//     orders  : receive 24557 BAR before their execution fees, next round at 1234568160
//     escrow  : 24690 FOO, 24560 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4 by stranger: swap out 24557 BAR credited to the orders; pending execution fee 1249 BAR went to protocol_fee; stranger earned 0
// [INFO] keeperA, keeperB, and stranger hold 0 FOO and 0 BAR
// [INFO] protocol_fee holds 1285 BAR, every execution fee the rounds forwarded
//
// [SCENARIO] done
