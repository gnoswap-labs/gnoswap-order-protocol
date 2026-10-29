// PKGPATH: gno.land/r/demo/main

// DCA order - execution delayed by two or more intervals. A late
// ExecuteGroup runs exactly one round of the normal size (missed slots are
// skipped, not batched), the cadence stays on the original slots, orders
// keep their round counts, and amounts stay exact.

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

	alice, bob := h.User("alice"), h.User("bob")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 5)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 3)
	g := h.ModelGroup(groupID)

	h.SkipToNext(groupID)
	t0 := h.Now()
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(t0+60, g.Next)

	println("[SCENARIO] 1. 2.5 intervals late: one round of the normal size")
	h.SkipTo(t0 + 210)
	h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1500), in)
	h.Eq(uint64(2), g.Round)
	h.Eq(t0+240, g.Next) // slots t0+120 and t0+180 were skipped, the cadence kept
	h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	h.CheckAll()

	println("[SCENARIO] 2. Exactly two intervals late, on a slot")
	h.SkipTo(t0 + 360)
	in, _ = h.Execute(0, cur, groupID)
	h.Eq(int64(1500), in)
	h.Eq(t0+420, g.Next)
	h.Ok(bobOrder.Ended(), "bob's 3 rounds are done after round 3")
	h.Eq(int64(1000), h.MustGroup(dca.GetGroup(groupID)).OrderAmount())

	println("[SCENARIO] 3. Ten intervals late")
	h.SkipTo(t0 + 1020)
	in, _ = h.Execute(0, cur, groupID)
	h.Eq(int64(1000), in)
	h.Eq(uint64(4), g.Round)
	h.Eq(t0+1080, g.Next)
	h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })

	println("[SCENARIO] 4. A day late; the last round still sells only 1000")
	h.SkipTo(t0 + 1080 + h.Day + 15)
	in, _ = h.Execute(0, cur, groupID)
	h.Eq(int64(1000), in)
	h.Eq(int64(0), h.MustGroup(dca.GetGroup(groupID)).OrderAmount())

	println("[SCENARIO] 5. Claims: each order was paid for its rounds only")
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Eq(int64(5), aliceOrder.Rounds)
	h.Eq(int64(3), bobOrder.Rounds)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	println("[INFO] alice paid", aliceOrder.Paid, "bob paid", bobOrder.Paid, "dust", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 5 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-5, deposit 5000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 5000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 1500 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 6500 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1496
//     round   : 1, sold 1500 FOO, swap out 1496 BAR, router fee 2 BAR, execution fee 14 BAR
//     orders  : receive 1482 BAR, next round at 1234567980
//     escrow  : 5000 FOO, 1482 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 1. 2.5 intervals late: one round of the normal size
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1496
//     round   : 2, sold 1500 FOO, swap out 1496 BAR, router fee 2 BAR, execution fee 14 BAR
//     orders  : receive 1482 BAR, next round at 1234568160
//     escrow  : 3500 FOO, 2964 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 2. Exactly two intervals late, on a slot
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1496
//     round   : 3, sold 1500 FOO, swap out 1496 BAR, router fee 2 BAR, execution fee 14 BAR
//     orders  : receive 1482 BAR, next round at 1234568340
//     escrow  : 2000 FOO, 4446 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 3. Ten intervals late
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 4, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234569000
//     escrow  : 1000 FOO, 5434 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 4. A day late; the last round still sells only 1000
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 5, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234655460
//     escrow  : 0 FOO, 6422 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 5. Claims: each order was paid for its rounds only
// [INFO] Claim order #1 by alice
//     paid    : 4939 BAR to alice, 4939 BAR claimed in total, completed
//     escrow  : 0 FOO, 1483 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 1481 BAR to bob, 1481 BAR claimed in total, completed
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] alice paid 4939 bob paid 1481 dust 2
// [SCENARIO] done
