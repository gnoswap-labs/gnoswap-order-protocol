// PKGPATH: gno.land/r/demo/main

// DCA order - keeper-restricted rounds with an execution fee. While
// ExecuteGroup is restricted to the DCA keeper role, other callers fail with
// [GNOSWAP-ORDER-DCA-025] and change nothing; the authorized keeper that
// runs a round receives exactly floor(orderAmount * executionFeeRate /
// 10000) of the input token. Revoking, re-granting, and making rounds public
// again move the fee to whoever is allowed to run the round.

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
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 50) // the 0.5% cap
	h.SetProtocolFeeRate(0, cur, 100)

	alice := h.User("alice")
	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 12_345, 6)
	h.SkipToNext(groupID)

	keeperA, keeperB, stranger := h.User("keeperA"), h.User("keeperB"), h.User("stranger")

	println("[SCENARIO] 1. Rounds restricted to the DCA keeper role; keeper A granted")
	testing.SetRealm(h.AdminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperA.Address())
	rejected(cur, keeperB, stranger, alice)

	println("[SCENARIO] 2. Keeper A runs the round and receives the exact execution fee")

	feeA := run(cur, keeperA)
	h.Eq(int64(12_345*50/10_000), feeA) // 61

	println("[SCENARIO] 3. Keeper A revoked, keeper B granted: B runs and earns the fee")
	testing.SetRealm(h.AdminRealm)
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, keeperA.Address())
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperB.Address())
	h.SkipToNext(groupID)
	rejected(cur, keeperA, stranger)
	run(cur, keeperB)
	h.Eq(feeA, h.BalanceOf(h.FooPath, keeperA.Address())) // A keeps only its first fee

	println("[SCENARIO] 4. A rate change applies from the next round: B earns the new 0.1% fee")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 10)
	h.SkipToNext(groupID)
	h.Eq(int64(12_345*10/10_000), run(cur, keeperB))

	println("[SCENARIO] 5. Rounds public again: anyone runs the round and earns the fee")
	testing.SetRealm(h.AdminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	h.SkipToNext(groupID)
	run(cur, stranger)
	h.Eq(int64(12_345*10/10_000), h.BalanceOf(h.FooPath, stranger.Address()))

	println("[SCENARIO] done")
}

// rejected checks that each caller is refused the round and nothing moves.
func rejected(cur realm, callers ...runtime.Realm) {
	for _, caller := range callers {
		testing.SetRealm(caller)
		balance := h.BalanceOf(h.FooPath, caller.Address())
		h.Aborts("[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper", func() {
			dca.ExecuteGroup(cross(cur), groupID, 0, 0)
		})
		h.Eq(balance, h.BalanceOf(h.FooPath, caller.Address()))
		h.CheckAll()
	}
}

// run executes the round as caller and returns the execution fee it earned.
func run(cur realm, caller runtime.Realm) int64 {
	testing.SetRealm(caller)
	before := h.BalanceOf(h.FooPath, caller.Address())
	h.Execute(0, cur, groupID) // checks the fee against the quote and the model
	fee := h.BalanceOf(h.FooPath, caller.Address()) - before
	println("[INFO] round", h.ModelGroup(groupID).Round, "executor fee", fee)

	return fee
}

// Output:
// [SCENARIO] 1. Rounds restricted to the DCA keeper role; keeper A granted
// [SCENARIO] 2. Keeper A runs the round and receives the exact execution fee
// [INFO] round 1 executor fee 61
// [SCENARIO] 3. Keeper A revoked, keeper B granted: B runs and earns the fee
// [INFO] round 2 executor fee 61
// [SCENARIO] 4. A rate change applies from the next round: B earns the new 0.1% fee
// [INFO] round 3 executor fee 12
// [SCENARIO] 5. Rounds public again: anyone runs the round and earns the fee
// [INFO] round 4 executor fee 12
// [SCENARIO] done
