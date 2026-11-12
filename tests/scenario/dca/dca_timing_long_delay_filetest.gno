// PKGPATH: gno.land/r/demo/main

// DCA order - execution delayed by two or more intervals. A late
// ExecuteGroup runs exactly one round of the normal size (missed slots are
// skipped, not batched), the cadence stays on the original slots, orders
// keep their round counts, and amounts stay exact.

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

	alice, bob           runtime.Realm
	aliceOrder, bobOrder *h.Order
	firstRoundTimestamp  int64
)

func main(cur realm) {
	setup(cur)
	runTwoAndAHalfIntervalsLate(cur)
	runTwoIntervalsLate(cur)
	runTenIntervalsLate(cur)
	runADayLate(cur)
	claimEachOrder(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)

	alice, bob = h.User("alice"), h.User("bob")
	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 5)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 3)
	g := h.ModelGroup(groupID)

	h.SkipToNext(groupID)
	firstRoundTimestamp = h.Now()
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(firstRoundTimestamp+60, g.Next)
	println()
}

// skipTo moves the clock to seconds after the first round and prints it.
func skipTo(seconds int64) {
	h.SkipTo(firstRoundTimestamp + seconds)
	h.Info(ufmt.Sprintf("Clock at %d, %d s after the first round", h.Now(), h.Now()-firstRoundTimestamp))
}

// expectNotDue calls ExecuteGroup again, as the keeper, and expects 009.
func expectNotDue(cur realm) {
	h.Info("ExecuteGroup " + h.Label(groupID) + " by keeper")
	h.Detail("input", "expectedAmountIn 0, amountOutMin 0")
	h.Aborts("[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
}

func runTwoAndAHalfIntervalsLate(cur realm) {
	println("[SCENARIO] 1. 2.5 intervals late: one round of the normal size")

	g := h.ModelGroup(groupID)
	t0 := firstRoundTimestamp

	skipTo(210)
	h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
	h.Info("GetExecutableGroups: " + h.Label(groupID) + " is due")

	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1500), in)
	h.Eq(uint64(2), g.Round)
	h.Eq(t0+240, g.Next) // slots t0+120 and t0+180 were skipped, the cadence kept
	expectNotDue(cur)
	h.CheckAll()

	println()
}

func runTwoIntervalsLate(cur realm) {
	println("[SCENARIO] 2. Exactly two intervals late, on a slot")

	g := h.ModelGroup(groupID)
	t0 := firstRoundTimestamp

	skipTo(360)

	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1500), in)
	h.Eq(t0+420, g.Next)
	h.Ok(bobOrder.Ended(), "bob's 3 rounds are done after round 3")

	orderAmount := h.MustGroup(dca.GetGroup(groupID)).OrderAmount()
	h.Eq(int64(1000), orderAmount)
	h.Info(ufmt.Sprintf("GetGroup %s: orderAmount %d FOO after bob's order ended", h.Label(groupID), orderAmount))

	println()
}

func runTenIntervalsLate(cur realm) {
	println("[SCENARIO] 3. Ten intervals late")

	g := h.ModelGroup(groupID)
	t0 := firstRoundTimestamp

	skipTo(1020)

	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1000), in)
	h.Eq(uint64(4), g.Round)
	h.Eq(t0+1080, g.Next)
	expectNotDue(cur)

	println()
}

func runADayLate(cur realm) {
	println("[SCENARIO] 4. A day late; the last round still sells only 1000")

	skipTo(1080 + h.Day + 15)

	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1000), in)

	orderAmount := h.MustGroup(dca.GetGroup(groupID)).OrderAmount()
	h.Eq(int64(0), orderAmount)
	h.Info(ufmt.Sprintf("GetGroup %s: orderAmount %d FOO, every order ended", h.Label(groupID), orderAmount))

	println()
}

func claimEachOrder(cur realm) {
	println("[SCENARIO] 5. Claims: each order was paid for its rounds only")

	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Eq(int64(5), aliceOrder.Rounds)
	h.Eq(int64(3), bobOrder.Rounds)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Info(ufmt.Sprintf("Alice was paid %d BAR for %d rounds, bob %d BAR for %d rounds; %d BAR dust stays in escrow",
		aliceOrder.Paid, aliceOrder.Rounds, bobOrder.Paid, bobOrder.Rounds, h.Escrow(h.BarPath)))

	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 5 rounds, execution fee 100 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-5, deposit 5000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 5000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 1500 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 6500 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1498
//     round   : 1, sold 1500 FOO, swap out 1498 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1498 BAR before their execution fees, next round at 1234567980
//     escrow  : 5000 FOO, 1498 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. 2.5 intervals late: one round of the normal size
// [INFO] Clock at 1234568130, 210 s after the first round
// [INFO] GetExecutableGroups: FOO>BAR:60:0 is due
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1498
//     round   : 2, sold 1500 FOO, swap out 1498 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1498 BAR before their execution fees, next round at 1234568160
//     escrow  : 3500 FOO, 2996 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 2. Exactly two intervals late, on a slot
// [INFO] Clock at 1234568280, 360 s after the first round
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1498
//     round   : 3, sold 1500 FOO, swap out 1498 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1498 BAR before their execution fees, next round at 1234568340
//     escrow  : 2000 FOO, 4494 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetGroup FOO>BAR:60:0: orderAmount 1000 FOO after bob's order ended
//
// [SCENARIO] 3. Ten intervals late
// [INFO] Clock at 1234568940, 1020 s after the first round
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 4, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234569000
//     escrow  : 1000 FOO, 5492 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 4. A day late; the last round still sells only 1000
// [INFO] Clock at 1234655415, 87495 s after the first round
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 5, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234655460
//     escrow  : 0 FOO, 6490 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetGroup FOO>BAR:60:0: orderAmount 0 FOO, every order ended
//
// [SCENARIO] 5. Claims: each order was paid for its rounds only
// [INFO] Claim order #1 by alice
//     paid    : 4942 BAR to alice, 4942 BAR claimed in total, execution fee 49 BAR at 100 bps, completed
//     escrow  : 0 FOO, 1548 BAR, pending execution fee 0 FOO / 49 BAR
// [INFO] Claim order #2 by bob
//     paid    : 1483 BAR to bob, 1483 BAR claimed in total, execution fee 14 BAR at 100 bps, completed
//     escrow  : 0 FOO, 65 BAR, pending execution fee 0 FOO / 63 BAR
// [INFO] Alice was paid 4942 BAR for 5 rounds, bob 1483 BAR for 3 rounds; 65 BAR dust stays in escrow
//
// [SCENARIO] done
