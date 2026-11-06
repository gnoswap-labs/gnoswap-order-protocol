// PKGPATH: gno.land/r/demo/main

// DCA order - the keeper's amountOutMin. A floor is quoted for
// expectedAmountIn, and the round reverts with [GNOSWAP-ORDER-DCA-032]
// unless the group orderAmount still equals it at inclusion: after a join
// (larger round) or a cancel (smaller round) the keeper quotes again.
// The check runs before any write, so the group and escrow are unchanged.
// Passing 0 for both runs the round without a floor; a floor without
// expectedAmountIn reverts with 032. Negative inputs are rejected with
// [GNOSWAP-ORDER-DCA-004] and change nothing.
// A floor above the real output reverts inside the router; a chain reverts
// that transaction (checked with state queries in
// tests/integration/testdata/dca_revert_atomicity.txtar), but filetest
// revive would keep the writes made before the abort, so it is not run here.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob, carol runtime.Realm
)

func main(cur realm) {
	setup(cur)
	rejectNegativeInputs(cur)
	revertStaleQuoteAfterJoin(cur)
	revertStaleQuoteAfterCancel(cur)
	requireQuotedInputForFloor(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)

	alice, bob, carol = h.User("alice"), h.User("bob"), h.User("carol")
	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 200_000, 4)
	h.SkipToNext(groupID)
	println()
}

// tryExecute calls ExecuteGroup directly, as the keeper, and expects it to
// revert with code.
func tryExecute(cur realm, expectedAmountIn int64, amountOutMin int64, code string) {
	h.Info("ExecuteGroup " + h.Label(groupID) + " by keeper")
	h.Detail("input", ufmt.Sprintf("expectedAmountIn %d, amountOutMin %d", expectedAmountIn, amountOutMin))
	h.Aborts(code, func() { dca.ExecuteGroup(cross(cur), groupID, expectedAmountIn, amountOutMin, 0) })
}

// printQuote prints a GetExecutionQuote result.
func printQuote(r h.RoundQuote) {
	h.Info("GetExecutionQuote " + h.Label(groupID))
	h.Detail("quote", ufmt.Sprintf("amountIn %d FOO, swap out %d BAR", r.AmountIn, r.SwapOut))
}

func rejectNegativeInputs(cur realm) {
	println("[SCENARIO] 1. Negative inputs are rejected before any write")

	testing.SetRealm(h.KeeperRealm)
	tryExecute(cur, -1, 0, "[GNOSWAP-ORDER-DCA-004]")
	tryExecute(cur, 0, -1, "[GNOSWAP-ORDER-DCA-004]")
	h.CheckAll()

	println()
}

func revertStaleQuoteAfterJoin(cur realm) {
	println("[SCENARIO] 2. A join between quote and inclusion: the stale quote reverts")

	q := h.Quote(groupID) // 200_000 in
	printQuote(q)

	floor := q.SwapOut * 99 / 100

	testing.SetRealm(bob)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100_000, 3) // round is now 300_000

	testing.SetRealm(h.KeeperRealm)
	tryExecute(cur, q.AmountIn, floor, "[GNOSWAP-ORDER-DCA-032]")
	h.CheckAll()

	r := h.Quote(groupID)
	printQuote(r)

	in, _ := h.ExecuteWith(0, cur, groupID, r.AmountIn, r.SwapOut*99/100)
	h.Eq(int64(300_000), in)

	println()
}

func revertStaleQuoteAfterCancel(cur realm) {
	println("[SCENARIO] 3. A cancel between quote and inclusion: the larger-round quote reverts")

	h.SkipToNext(groupID)
	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 150_000, 2) // round 450_000
	q := h.Quote(groupID)
	printQuote(q)

	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder) // round back to 300_000

	// Rescaled to 300_000, the 450_000 floor would keep the larger trade's
	// price impact and leave room below the smaller round's own quote.
	testing.SetRealm(h.KeeperRealm)
	tryExecute(cur, q.AmountIn, q.SwapOut, "[GNOSWAP-ORDER-DCA-032]")
	h.CheckAll()

	r := h.Quote(groupID)
	printQuote(r)
	h.Ok(r.SwapOut*450_000 > q.SwapOut*300_000, "the smaller round gets a better price than the larger one")
	h.ExecuteWith(0, cur, groupID, r.AmountIn, r.SwapOut)

	println()
}

func requireQuotedInputForFloor(cur realm) {
	println("[SCENARIO] 4. A floor needs its quoted input; 0 for both runs without a floor")

	h.SkipToNext(groupID)

	r := h.Quote(groupID)
	printQuote(r)
	tryExecute(cur, 0, r.SwapOut, "[GNOSWAP-ORDER-DCA-032]")
	h.CheckAll()
	h.ExecuteWith(0, cur, groupID, r.AmountIn, r.SwapOut)
	h.SkipToNext(groupID)
	h.ExecuteWith(0, cur, groupID, 0, 0)

	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 200000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 800000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 800000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. Negative inputs are rejected before any write
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn -1, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin -1
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
//
// [SCENARIO] 2. A join between quote and inclusion: the stale quote reverts
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     quote   : amountIn 200000 FOO, swap out 198043 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 300000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 1100000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 200000, amountOutMin 196062
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-032]"
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     quote   : amountIn 300000 FOO, swap out 295909 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 300000, amountOutMin 292949
//     round   : 1, sold 300000 FOO, swap out 295909 BAR, router fee 444 BAR, execution fee 2959 BAR
//     orders  : receive 292950 BAR, next round at 1234567980
//     escrow  : 800000 FOO, 292950 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 3. A cancel between quote and inclusion: the larger-round quote reverts
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 150000 FOO per round, 2 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 2-3, deposit 300000 FOO, next round at 1234567980
//     logs    : rounds 2-3
//     escrow  : 1100000 FOO, 292950 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     quote   : amountIn 450000 FOO, swap out 431148 BAR
// [INFO] CancelOrder order #3 by carol
//     refund  : 300000 FOO
//     paid    : 0 BAR to carol, 0 BAR claimed in total, completed
//     escrow  : 800000 FOO, 292950 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 450000, amountOutMin 431148
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-032]"
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     quote   : amountIn 300000 FOO, swap out 289088 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 300000, amountOutMin 289088
//     round   : 2, sold 300000 FOO, swap out 289088 BAR, router fee 434 BAR, execution fee 2890 BAR
//     orders  : receive 286198 BAR, next round at 1234568040
//     escrow  : 500000 FOO, 579148 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 4. A floor needs its quoted input; 0 for both runs without a floor
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     quote   : amountIn 300000 FOO, swap out 282500 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 282500
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-032]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 300000, amountOutMin 282500
//     round   : 3, sold 300000 FOO, swap out 282500 BAR, router fee 424 BAR, execution fee 2825 BAR
//     orders  : receive 279675 BAR, next round at 1234568100
//     escrow  : 200000 FOO, 858823 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 4, sold 200000 FOO, swap out 184784 BAR, router fee 277 BAR, execution fee 1847 BAR
//     orders  : receive 182937 BAR, next round at 1234568160
//     escrow  : 0 FOO, 1041760 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] done
