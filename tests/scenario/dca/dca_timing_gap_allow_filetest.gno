// PKGPATH: gno.land/r/demo/main

// DCA order - minimum execution gap: when the next slot is at least the gap
// (half an interval by default) after a late round, it executes there.
// Boundaries: 30s late (next slot exactly 30s away) and 25s late execute at
// the next slot; with a 0 or 2500 gap rate the plain or quarter gap holds.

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

	alice := h.User("alice")
	testing.SetRealm(alice)

	order := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2000, 10)
	g := h.ModelGroup(groupID)

	h.SkipToNext(groupID)
	t0 := h.Now()
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID) // round 1 at t0

	println("[SCENARIO] 1. 30s late: the next slot is exactly half an interval away and runs")
	h.SkipTo(t0 + 90)
	h.Execute(0, cur, groupID)
	h.Eq(t0+120, g.Next)
	h.SkipTo(t0 + 115)
	h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	h.CheckAll()
	h.SkipTo(t0 + 120) // 30s after round 2
	h.Execute(0, cur, groupID)
	h.Eq(t0+180, g.Next)

	println("[SCENARIO] 2. 25s late: the next slot is 35s away and runs")
	h.SkipTo(t0 + 205)
	h.Execute(0, cur, groupID)
	h.Eq(t0+240, g.Next)
	h.SkipTo(t0 + 240)
	h.Execute(0, cur, groupID)

	println("[SCENARIO] 3. Gap rate 0: a round 55s late is followed 5s later")
	testing.SetRealm(h.AdminRealm)
	h.SetMinExecutionGapRate(0, cur, 0)
	testing.SetRealm(h.KeeperRealm)
	h.SkipTo(t0 + 355)
	h.Execute(0, cur, groupID)
	h.Eq(t0+360, g.Next)
	h.SkipTo(t0 + 360)
	h.Execute(0, cur, groupID)

	println("[SCENARIO] 4. Gap rate 2500 (15s): 45s late runs again 15s later, 50s late skips a slot")
	testing.SetRealm(h.AdminRealm)
	h.SetMinExecutionGapRate(0, cur, 2500)
	testing.SetRealm(h.KeeperRealm)
	h.SkipTo(t0 + 465)
	h.Execute(0, cur, groupID)
	h.Eq(t0+480, g.Next)
	h.SkipTo(t0 + 480)
	h.Execute(0, cur, groupID)
	h.SkipTo(t0 + 590)
	h.Execute(0, cur, groupID)
	h.Eq(t0+660, g.Next)

	println("[SCENARIO] 5. Every round sold exactly the order amount")
	// Rounds at t0, +90, +120, +205, +240, +355, +360, +465, +480, +590.
	h.Eq(uint64(10), g.Round)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Eq(int64(0), h.MustGroup(dca.GetGroup(groupID)).OrderAmount())
	testing.SetRealm(alice)
	h.Claim(0, cur, order)
	h.Ok(!h.OrderExists(order.ID), "completed")
	println("[INFO] alice paid", order.Paid, "over", order.Rounds, "rounds; pro-rata floor", order.FloorSum)

	println("[SCENARIO] done")
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 10 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-10, deposit 20000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7-9, 10
//     escrow  : 20000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 1, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1977 BAR, next round at 1234567980
//     escrow  : 18000 FOO, 1977 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 1. 30s late: the next slot is exactly half an interval away and runs
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 2, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1977 BAR, next round at 1234568040
//     escrow  : 16000 FOO, 3954 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 3, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1977 BAR, next round at 1234568100
//     escrow  : 14000 FOO, 5931 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 2. 25s late: the next slot is 35s away and runs
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1995
//     round   : 4, sold 2000 FOO, swap out 1995 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1976 BAR, next round at 1234568160
//     escrow  : 12000 FOO, 7907 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1995
//     round   : 5, sold 2000 FOO, swap out 1995 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1976 BAR, next round at 1234568220
//     escrow  : 10000 FOO, 9883 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 3. Gap rate 0: a round 55s late is followed 5s later
// [INFO] SetMinExecutionGapRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1995
//     round   : 6, sold 2000 FOO, swap out 1995 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1976 BAR, next round at 1234568280
//     escrow  : 8000 FOO, 11859 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1994
//     round   : 7, sold 2000 FOO, swap out 1994 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1975 BAR, next round at 1234568340
//     escrow  : 6000 FOO, 13834 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 4. Gap rate 2500 (15s): 45s late runs again 15s later, 50s late skips a slot
// [INFO] SetMinExecutionGapRate 2500 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1994
//     round   : 8, sold 2000 FOO, swap out 1994 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1975 BAR, next round at 1234568400
//     escrow  : 4000 FOO, 15809 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1994
//     round   : 9, sold 2000 FOO, swap out 1994 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1975 BAR, next round at 1234568460
//     escrow  : 2000 FOO, 17784 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1994
//     round   : 10, sold 2000 FOO, swap out 1994 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1975 BAR, next round at 1234568580
//     escrow  : 0 FOO, 19759 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 5. Every round sold exactly the order amount
// [INFO] Claim order #1 by alice
//     paid    : 19758 BAR to alice, 19758 BAR claimed in total, completed
//     escrow  : 0 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] alice paid 19758 over 10 rounds; pro-rata floor 19759
// [SCENARIO] done
