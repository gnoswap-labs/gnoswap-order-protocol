// PKGPATH: gno.land/r/demo/main

// DCA order - keeper-only rounds and the execution fee. From deployment
// ExecuteGroup is assigned to the DCA keeper role: any caller without it,
// the order owner included, fails with [GNOSWAP-ORDER-DCA-025] and changes
// nothing. The granted keeper that runs a round receives exactly
// floor(swapAmountOut * executionFeeRate / 10000) in the output token and
// nothing in the input token. Revoking, granting, a rate change, and
// making rounds public move the fee to whoever may run the round.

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

	println("[SCENARIO] 2. Keeper A is granted, runs the round, and earns the fee in BAR")
	testing.SetRealm(h.AdminRealm)
	h.GrantKeeper(0, cur, keeperA.Address())
	rejected(cur, keeperB, stranger, alice)
	feeA := run(cur, keeperA)
	h.Ok(feeA > 0, "the default 15 bps fee is paid")

	println("[SCENARIO] 3. Keeper A revoked, keeper B granted: B runs and earns the fee")
	testing.SetRealm(h.AdminRealm)
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, keeperA.Address())
	h.GrantKeeper(0, cur, keeperB.Address())
	h.SkipToNext(groupID)
	rejected(cur, keeperA, stranger)
	run(cur, keeperB)
	h.Eq(feeA, h.BalanceOf(h.BarPath, keeperA.Address())) // A keeps only its first fee

	println("[SCENARIO] 4. A rate change applies from the next round: B earns the 10% maximum")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 1000)
	h.SkipToNext(groupID)
	r := h.Quote(groupID)
	h.Eq(r.SwapOut/10, run(cur, keeperB))

	println("[SCENARIO] 5. Rounds made public: anyone runs the round and earns the fee")
	testing.SetRealm(h.AdminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	h.SkipToNext(groupID)
	r = h.Quote(groupID)

	run(cur, stranger)
	h.Eq(r.ExecutionFee, h.BalanceOf(h.BarPath, stranger.Address()))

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

// run executes the round as caller and returns the execution fee it earned,
// paid in the output token; its input token balance does not move.
func run(cur realm, caller runtime.Realm) int64 {
	testing.SetRealm(caller)
	fooBefore := h.BalanceOf(h.FooPath, caller.Address())
	barBefore := h.BalanceOf(h.BarPath, caller.Address())
	r := h.Quote(groupID)
	h.Execute(0, cur, groupID) // checks the fee against the quote and the model
	fee := h.BalanceOf(h.BarPath, caller.Address()) - barBefore
	h.Eq(r.ExecutionFee, fee)
	h.Eq(fooBefore, h.BalanceOf(h.FooPath, caller.Address()))
	println("[INFO] round", h.ModelGroup(groupID).Round, "swap out", r.SwapOut, "executor fee", fee)

	return fee
}

// Output:
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=12345 rounds=1-6 deposit=74070 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6]
// [INFO] escrow FOO=74070 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 1. Rounds are keeper-only from deployment; nobody holds the role yet
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [SCENARIO] 2. Keeper A is granted, runs the round, and earns the fee in BAR
// [INFO] keeper granted=keeperA
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeperA amountIn=12345 swapOut=12314 routerFee=18 executionFee=18 protocolFee=18 orderOut=12278 next=1234567980
// [INFO] escrow FOO=61725 BAR=12278 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 1 swap out 12314 executor fee 18
// [SCENARIO] 3. Keeper A revoked, keeper B granted: B runs and earns the fee
// [INFO] keeper granted=keeperB
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeperB amountIn=12345 swapOut=12302 routerFee=18 executionFee=18 protocolFee=18 orderOut=12266 next=1234568040
// [INFO] escrow FOO=49380 BAR=24544 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 2 swap out 12302 executor fee 18
// [SCENARIO] 4. A rate change applies from the next round: B earns the 10% maximum
// [INFO] config executionFeeRate=1000
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeperB amountIn=12345 swapOut=12290 routerFee=18 executionFee=1229 protocolFee=18 orderOut=11043 next=1234568100
// [INFO] escrow FOO=37035 BAR=35587 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 3 swap out 12290 executor fee 1229
// [SCENARIO] 5. Rounds made public: anyone runs the round and earns the fee
// [INFO] round group=FOO>BAR:60:0 round=4 executor=stranger amountIn=12345 swapOut=12278 routerFee=18 executionFee=1227 protocolFee=18 orderOut=11033 next=1234568160
// [INFO] escrow FOO=24690 BAR=46620 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 4 swap out 12278 executor fee 1227
// [SCENARIO] done
