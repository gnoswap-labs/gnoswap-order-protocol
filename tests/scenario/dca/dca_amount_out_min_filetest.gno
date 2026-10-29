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
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)

	alice, bob, carol := h.User("alice"), h.User("bob"), h.User("carol")
	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 200_000, 4)
	h.SkipToNext(groupID)

	println("[SCENARIO] 1. Negative inputs are rejected before any write")
	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.ExecuteGroup(cross(cur), groupID, -1, 0) })
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, -1) })
	h.CheckAll()

	println("[SCENARIO] 2. A join between quote and inclusion: the stale quote reverts")

	q := h.Quote(groupID) // 200_000 in
	floor := q.SwapOut * 99 / 100

	testing.SetRealm(bob)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100_000, 3) // round is now 300_000

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-032]", func() { dca.ExecuteGroup(cross(cur), groupID, q.AmountIn, floor) })
	h.CheckAll()

	r := h.Quote(groupID)
	in, _ := h.ExecuteWith(0, cur, groupID, r.AmountIn, r.SwapOut*99/100)
	h.Eq(int64(300_000), in)
	println("[INFO] quoted", q.SwapOut, "for 200000; requoted", r.SwapOut, "for 300000")

	println("[SCENARIO] 3. A cancel between quote and inclusion: the larger-round quote reverts")
	h.SkipToNext(groupID)
	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 150_000, 2) // round 450_000
	q = h.Quote(groupID)

	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder) // round back to 300_000

	// Rescaled to 300_000, the 450_000 floor would keep the larger trade's
	// price impact and leave room below the smaller round's own quote.
	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-032]", func() { dca.ExecuteGroup(cross(cur), groupID, q.AmountIn, q.SwapOut) })
	h.CheckAll()

	r = h.Quote(groupID)
	h.Ok(r.SwapOut*450_000 > q.SwapOut*300_000, "the smaller round gets a better price than the larger one")
	h.ExecuteWith(0, cur, groupID, r.AmountIn, r.SwapOut)
	println("[INFO] quoted", q.SwapOut, "for 450000; requoted", r.SwapOut, "for 300000")

	println("[SCENARIO] 4. A floor needs its quoted input; 0 for both runs without a floor")
	h.SkipToNext(groupID)
	r = h.Quote(groupID)
	h.Aborts("[GNOSWAP-ORDER-DCA-032]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, r.SwapOut) })
	h.CheckAll()
	h.ExecuteWith(0, cur, groupID, r.AmountIn, r.SwapOut)
	h.SkipToNext(groupID)
	h.ExecuteWith(0, cur, groupID, 0, 0)

	println("[SCENARIO] done")
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 200000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 800000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 800000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 1. Negative inputs are rejected before any write
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [SCENARIO] 2. A join between quote and inclusion: the stale quote reverts
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 300000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 1100000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-032]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 300000, amountOutMin 292949
//     round   : 1, sold 300000 FOO, swap out 295909 BAR, router fee 444 BAR, execution fee 2959 BAR
//     orders  : receive 292950 BAR, next round at 1234567980
//     escrow  : 800000 FOO, 292950 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] quoted 198043 for 200000; requoted 295909 for 300000
// [SCENARIO] 3. A cancel between quote and inclusion: the larger-round quote reverts
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 150000 FOO per round, 2 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 2-3, deposit 300000 FOO, next round at 1234567980
//     logs    : rounds 2-3
//     escrow  : 1100000 FOO, 292950 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #3 by carol
//     refund  : 300000 FOO
//     paid    : 0 BAR to carol, 0 BAR claimed in total, completed
//     escrow  : 800000 FOO, 292950 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-032]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 300000, amountOutMin 289088
//     round   : 2, sold 300000 FOO, swap out 289088 BAR, router fee 434 BAR, execution fee 2890 BAR
//     orders  : receive 286198 BAR, next round at 1234568040
//     escrow  : 500000 FOO, 579148 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] quoted 431148 for 450000; requoted 289088 for 300000
// [SCENARIO] 4. A floor needs its quoted input; 0 for both runs without a floor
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
// [SCENARIO] done
