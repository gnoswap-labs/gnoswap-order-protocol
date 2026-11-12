// PKGPATH: gno.land/r/demo/main

// DCA order - minimum execution gap: when the next slot is at least the gap
// (half an interval by default) after a late round, it executes there.
// Boundaries: 30s late (next slot exactly 30s away) and 25s late execute at
// the next slot; with a 0 or 2500 gap rate the plain or quarter gap holds.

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

	alice runtime.Realm
	order *h.Order
	g     *h.Group
	t0    int64
)

func main(cur realm) {
	setup(cur)
	runThirtySecondsLate(cur)
	runTwentyFiveSecondsLate(cur)
	runWithoutAGap(cur)
	runWithAQuarterGap(cur)
	settleTheOrder(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)

	alice = h.User("alice")
	testing.SetRealm(alice)

	order = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2000, 10)
	g = h.ModelGroup(groupID)

	h.SkipToNext(groupID)
	t0 = h.Now()
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID) // round 1 at t0
	h.Info(ufmt.Sprintf("Round 1 ran on time at t0 = %d", t0))
	println()
}

func runThirtySecondsLate(cur realm) {
	println("[SCENARIO] 1. 30s late: the next slot is exactly half an interval away and runs")
	h.SkipTo(t0 + 90)
	h.Execute(0, cur, groupID)
	h.Eq(t0+120, g.Next)
	h.Info("Round 2 ran at t0+90 (30s late); the next round is at t0+120")
	h.SkipTo(t0 + 115)
	h.Info("ExecuteGroup FOO>BAR:60:0 by keeper at t0+115 (before the slot)")
	h.Aborts("[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	h.CheckAll()
	h.SkipTo(t0 + 120) // 30s after round 2
	h.Execute(0, cur, groupID)
	h.Eq(t0+180, g.Next)
	h.Info("Round 3 ran at t0+120, 30s after round 2; the next round is at t0+180")
	println()
}

func runTwentyFiveSecondsLate(cur realm) {
	println("[SCENARIO] 2. 25s late: the next slot is 35s away and runs")
	h.SkipTo(t0 + 205)
	h.Execute(0, cur, groupID)
	h.Eq(t0+240, g.Next)
	h.Info("Round 4 ran at t0+205 (25s late); the next round is at t0+240")
	h.SkipTo(t0 + 240)
	h.Execute(0, cur, groupID)
	h.Info("Round 5 ran at t0+240")
	println()
}

func runWithoutAGap(cur realm) {
	println("[SCENARIO] 3. Gap rate 0: a round 55s late is followed 5s later")
	testing.SetRealm(h.AdminRealm)
	h.SetMinExecutionGapRate(0, cur, 0)
	testing.SetRealm(h.KeeperRealm)
	h.SkipTo(t0 + 355)
	h.Execute(0, cur, groupID)
	h.Eq(t0+360, g.Next)
	h.Info("Round 6 ran at t0+355 (55s late); the next round is at t0+360")
	h.SkipTo(t0 + 360)
	h.Execute(0, cur, groupID)
	h.Info("Round 7 ran at t0+360, 5s later")
	println()
}

func runWithAQuarterGap(cur realm) {
	println("[SCENARIO] 4. Gap rate 2500 (15s): 45s late runs again 15s later, 50s late skips a slot")
	testing.SetRealm(h.AdminRealm)
	h.SetMinExecutionGapRate(0, cur, 2500)
	testing.SetRealm(h.KeeperRealm)
	h.SkipTo(t0 + 465)
	h.Execute(0, cur, groupID)
	h.Eq(t0+480, g.Next)
	h.Info("Round 8 ran at t0+465 (45s late); the next round is at t0+480")
	h.SkipTo(t0 + 480)
	h.Execute(0, cur, groupID)
	h.Info("Round 9 ran at t0+480, 15s later")
	h.SkipTo(t0 + 590)
	h.Execute(0, cur, groupID)
	h.Eq(t0+660, g.Next)
	h.Info("Round 10 ran at t0+590 (50s late); the slot at t0+600 is skipped, the next is at t0+660")
	println()
}

func settleTheOrder(cur realm) {
	println("[SCENARIO] 5. Every round sold exactly the order amount")
	// Rounds at t0, +90, +120, +205, +240, +355, +360, +465, +480, +590.
	h.Eq(uint64(10), g.Round)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Eq(int64(0), h.MustGroup(dca.GetGroup(groupID)).OrderAmount())
	testing.SetRealm(alice)
	h.Claim(0, cur, order)
	h.Ok(!h.OrderExists(order.ID), "completed")
	h.Info(ufmt.Sprintf("Order #%d: alice was paid %d BAR over %d rounds (pro-rata floor %d BAR)", order.ID, order.Paid, order.Rounds, order.FloorSum))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 10 rounds, execution fee 100 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-10, deposit 20000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7-9, 10
//     escrow  : 20000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1998
//     round   : 1, sold 2000 FOO, swap out 1998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1998 BAR before their execution fees, next round at 1234567980
//     escrow  : 18000 FOO, 1998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1 ran on time at t0 = 1234567920
//
// [SCENARIO] 1. 30s late: the next slot is exactly half an interval away and runs
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1998
//     round   : 2, sold 2000 FOO, swap out 1998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1998 BAR before their execution fees, next round at 1234568040
//     escrow  : 16000 FOO, 3996 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2 ran at t0+90 (30s late); the next round is at t0+120
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper at t0+115 (before the slot)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1998
//     round   : 3, sold 2000 FOO, swap out 1998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1998 BAR before their execution fees, next round at 1234568100
//     escrow  : 14000 FOO, 5994 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3 ran at t0+120, 30s after round 2; the next round is at t0+180
//
// [SCENARIO] 2. 25s late: the next slot is 35s away and runs
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1997
//     round   : 4, sold 2000 FOO, swap out 1997 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1997 BAR before their execution fees, next round at 1234568160
//     escrow  : 12000 FOO, 7991 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4 ran at t0+205 (25s late); the next round is at t0+240
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1997
//     round   : 5, sold 2000 FOO, swap out 1997 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1997 BAR before their execution fees, next round at 1234568220
//     escrow  : 10000 FOO, 9988 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5 ran at t0+240
//
// [SCENARIO] 3. Gap rate 0: a round 55s late is followed 5s later
// [INFO] SetMinExecutionGapRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1997
//     round   : 6, sold 2000 FOO, swap out 1997 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1997 BAR before their execution fees, next round at 1234568280
//     escrow  : 8000 FOO, 11985 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6 ran at t0+355 (55s late); the next round is at t0+360
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 7, sold 2000 FOO, swap out 1996 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1996 BAR before their execution fees, next round at 1234568340
//     escrow  : 6000 FOO, 13981 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 7 ran at t0+360, 5s later
//
// [SCENARIO] 4. Gap rate 2500 (15s): 45s late runs again 15s later, 50s late skips a slot
// [INFO] SetMinExecutionGapRate 2500 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 8, sold 2000 FOO, swap out 1996 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1996 BAR before their execution fees, next round at 1234568400
//     escrow  : 4000 FOO, 15977 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 8 ran at t0+465 (45s late); the next round is at t0+480
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 9, sold 2000 FOO, swap out 1996 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1996 BAR before their execution fees, next round at 1234568460
//     escrow  : 2000 FOO, 17973 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 9 ran at t0+480, 15s later
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 10, sold 2000 FOO, swap out 1996 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1996 BAR before their execution fees, next round at 1234568580
//     escrow  : 0 FOO, 19969 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 10 ran at t0+590 (50s late); the slot at t0+600 is skipped, the next is at t0+660
//
// [SCENARIO] 5. Every round sold exactly the order amount
// [INFO] Claim order #1 by alice
//     paid    : 19769 BAR to alice, 19769 BAR claimed in total, execution fee 199 BAR at 100 bps, completed
//     escrow  : 0 FOO, 200 BAR, pending execution fee 0 FOO / 199 BAR
// [INFO] Order #1: alice was paid 19769 BAR over 10 rounds (pro-rata floor 19969 BAR)
//
// [SCENARIO] done
