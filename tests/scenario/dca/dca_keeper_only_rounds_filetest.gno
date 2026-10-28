// PKGPATH: gno.land/r/demo/main

// DCA order - keeper-only rounds. From deployment ExecuteGroup is assigned to
// the DCA keeper role: any caller without it, the admin and the order owner
// included, fails with [GNOSWAP-ORDER-DCA-025] and changes nothing. A
// granted keeper runs the round but earns no tokens in either token: the
// round's single execution fee goes to protocol_fee. (A keeper's reward is
// the storage deposit refunded when it releases execution logs, checked on a
// node in tests/integration/testdata/dca_keeper_rounds_on_node.txtar.)
// Revoking, granting, and making rounds public move who may run the round.

package main

import (
	"chain/runtime"
	"testing"

	manager "gno.land/p/gnoswap/order/access/manager/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.SetupFaucet(0, cur) // no keeper granted yet
	h.CreatePool(0, cur, h.Fee500)
	h.Mint(0, cur, h.Fee500, "10000000", -10000, 10000)

	alice := h.User("alice")
	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 12_345, 6)
	h.SkipToNext(groupID)

	keeperA, keeperB, stranger := h.User("keeperA"), h.User("keeperB"), h.User("stranger")

	println("[SCENARIO] 1. Rounds are keeper-only from deployment; nobody holds the role yet")
	h.Eq(keeper.DCAKeeperRole.Uint64(), keeper.GetTargetFunctionRole(keeper.DCATarget, keeper.SelectorExecuteGroup).Uint64())
	rejected(cur, keeperA, keeperB, stranger, alice, h.AdminRealm)

	println("[SCENARIO] 2. Keeper A is granted and runs the round; the fee goes to protocol_fee, not to A")
	testing.SetRealm(h.AdminRealm)
	h.GrantKeeper(0, cur, keeperA.Address())
	rejected(cur, keeperB, stranger, alice)
	run(cur, keeperA)

	println("[SCENARIO] 3. Keeper A revoked, keeper B granted: only B runs the round")
	testing.SetRealm(h.AdminRealm)
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, keeperA.Address())
	h.GrantKeeper(0, cur, keeperB.Address())
	h.SkipToNext(groupID)
	rejected(cur, keeperA, stranger)
	run(cur, keeperB)

	println("[SCENARIO] 4. At the 10% maximum rate the keeper still earns nothing")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 1000)
	h.SkipToNext(groupID)
	run(cur, keeperB)

	println("[SCENARIO] 5. Rounds made public: anyone runs the round")
	testing.SetRealm(h.AdminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	h.SkipToNext(groupID)
	run(cur, stranger)

	for _, k := range []runtime.Realm{keeperA, keeperB, stranger} {
		h.Eq(int64(0), h.BalanceOf(h.FooPath, k.Address()))
		h.Eq(int64(0), h.BalanceOf(h.BarPath, k.Address()))
	}

	println("[SCENARIO] done")
}

// rejected checks that each caller is refused the round and nothing moves.
func rejected(cur realm, callers ...runtime.Realm) {
	for _, caller := range callers {
		testing.SetRealm(caller)

		foo := h.BalanceOf(h.FooPath, caller.Address())
		bar := h.BalanceOf(h.BarPath, caller.Address())

		h.Aborts("[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper", func() {
			dca.ExecuteGroup(cross(cur), groupID, 0, 0)
		})
		h.Eq(foo, h.BalanceOf(h.FooPath, caller.Address()))
		h.Eq(bar, h.BalanceOf(h.BarPath, caller.Address()))
		h.CheckAll()
	}
}

// run executes the round as caller: the caller's balances do not move and
// protocol_fee receives the router fee and the execution fee.
func run(cur realm, caller runtime.Realm) {
	testing.SetRealm(caller)

	foo := h.BalanceOf(h.FooPath, caller.Address())
	bar := h.BalanceOf(h.BarPath, caller.Address())
	pf := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	r := h.Quote(groupID)

	h.Execute(0, cur, groupID)
	h.Eq(foo, h.BalanceOf(h.FooPath, caller.Address()))
	h.Eq(bar, h.BalanceOf(h.BarPath, caller.Address()))
	h.Eq(pf+r.RouterFee+r.ExecutionFee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	println("[INFO] round", h.ModelGroup(groupID).Round, "executor", h.Name(caller.Address()), "swapOut", r.SwapOut,
		"executionFee", r.ExecutionFee, "to protocol_fee; executor earned 0")
}

// Output:
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=12345 rounds=1-6 deposit=74070 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6]
// [INFO] escrow FOO=74070 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 1. Rounds are keeper-only from deployment; nobody holds the role yet
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [SCENARIO] 2. Keeper A is granted and runs the round; the fee goes to protocol_fee, not to A
// [INFO] keeper granted=keeperA
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeperA amountIn=12345 swapOut=12314 routerFee=18 executionFee=18 orderOut=12296 next=1234567980
// [INFO] escrow FOO=61725 BAR=12296 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 1 executor keeperA swapOut 12314 executionFee 18 to protocol_fee; executor earned 0
// [SCENARIO] 3. Keeper A revoked, keeper B granted: only B runs the round
// [INFO] keeper granted=keeperB
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeperB amountIn=12345 swapOut=12302 routerFee=18 executionFee=18 orderOut=12284 next=1234568040
// [INFO] escrow FOO=49380 BAR=24580 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 2 executor keeperB swapOut 12302 executionFee 18 to protocol_fee; executor earned 0
// [SCENARIO] 4. At the 10% maximum rate the keeper still earns nothing
// [INFO] config executionFeeRate=1000
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeperB amountIn=12345 swapOut=12290 routerFee=18 executionFee=1229 orderOut=11061 next=1234568100
// [INFO] escrow FOO=37035 BAR=35641 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 3 executor keeperB swapOut 12290 executionFee 1229 to protocol_fee; executor earned 0
// [SCENARIO] 5. Rounds made public: anyone runs the round
// [INFO] round group=FOO>BAR:60:0 round=4 executor=stranger amountIn=12345 swapOut=12278 routerFee=18 executionFee=1227 orderOut=11051 next=1234568160
// [INFO] escrow FOO=24690 BAR=46692 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 4 executor stranger swapOut 12278 executionFee 1227 to protocol_fee; executor earned 0
// [SCENARIO] done
