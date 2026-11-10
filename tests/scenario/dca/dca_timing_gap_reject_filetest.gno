// PKGPATH: gno.land/r/demo/main

// DCA order - minimum execution gap (default minExecutionGapRate 5000, half
// an interval). After a late round, an ExecuteGroup sooner than the gap, or
// before the next slot at least a gap away, fails with
// [GNOSWAP-ORDER-DCA-009] and changes nothing. A full-interval gap skips the
// slot after any late round. Skipped slots do not cost the order a round.

package main

import (
	"strings"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice = h.User("alice")
	order *h.Order
	t0    int64
)

func main(cur realm) {
	setup(cur)
	runRoundsOnCadence(cur)
	skipSlotInsideGap(cur)
	runAtNextSlot(cur)
	skipSlotWithFullIntervalGap(cur)
	keepAllRounds(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 20)
	h.Eq(int64(5000), h.Config().MinExecutionGapRate())
	h.Info(ufmt.Sprintf("Default minExecutionGapRate is %d bps (half an interval)", h.Config().MinExecutionGapRate()))

	testing.SetRealm(alice)

	order = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 10)

	println()
}

func runRoundsOnCadence(cur realm) {
	println("[SCENARIO] 1. Rounds 1-2 on the cadence")

	g := h.ModelGroup(groupID)
	h.SkipToNext(groupID)
	t0 = h.Now()
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(t0+60, g.Next)
	h.SkipTo(t0 + 60)
	h.Execute(0, cur, groupID)
	h.Eq(t0+120, g.Next)
	println()
}

func skipSlotInsideGap(cur realm) {
	println("[SCENARIO] 2. Round 3 runs 35s late; the slot 25s later is skipped")

	g := h.ModelGroup(groupID)
	h.SkipTo(t0 + 155)
	h.Execute(0, cur, groupID)
	h.Eq(t0+240, g.Next) // without the gap: t0+180, only 25s later

	for _, at := range []int64{t0 + 180, t0 + 185, t0 + 235} {
		h.SkipTo(at)
		h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))
		h.Ok(strings.Contains(dca.GetExecutionQuote(groupID), `"executable":false`), "not executable before the slot")

		msg := ufmt.Sprintf("[GNOSWAP-ORDER-DCA-009] group is not executable || groupId(%s) next execution at %d, now %d", groupID, t0+240, at)
		h.Aborts(msg, func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
		h.CheckAll()
		h.Info(ufmt.Sprintf("At t0+%d (%ds after round 3) the group is not executable: ExecuteGroup rejected with 009", at-t0, at-(t0+155)))
	}

	println()
}

func runAtNextSlot(cur realm) {
	println("[SCENARIO] 3. At the next slot the round executes")

	g := h.ModelGroup(groupID)
	h.SkipTo(t0 + 240)
	h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1000), in)
	h.Eq(t0+300, g.Next)
	println()
}

func skipSlotWithFullIntervalGap(cur realm) {
	println("[SCENARIO] 4. A full-interval gap (10000) skips the slot after any late round")

	g := h.ModelGroup(groupID)
	testing.SetRealm(h.AdminRealm)
	h.SetMinExecutionGapRate(0, cur, 10_000)
	h.SkipTo(t0 + 305) // 5s late
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(t0+420, g.Next) // t0+360 is only 55s away
	h.SkipTo(t0 + 360)
	h.Aborts("[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	h.CheckAll()
	h.SkipTo(t0 + 420)
	h.Execute(0, cur, groupID)
	println()
}

func keepAllRounds(cur realm) {
	println("[SCENARIO] 5. The order kept its 10 rounds; a skipped slot is not a lost round")

	g := h.ModelGroup(groupID)
	h.Eq(uint64(6), g.Round) // rounds at t0, +60, +155, +240, +305, +420
	h.Eq(int64(1000), g.OrderAmount())
	h.Eq(int64(4000), h.Escrow(h.FooPath))
	h.Info(ufmt.Sprintf("After %d rounds the group still sells %d FOO per round, %d FOO in escrow", g.Round, g.OrderAmount(), h.Escrow(h.FooPath)))
	testing.SetRealm(alice)
	h.Cancel(0, cur, order)
	h.Eq(int64(4000), order.Refunded)
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 20 bps
// [INFO] Default minExecutionGapRate is 5000 bps (half an interval)
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 10 rounds, execution fee 20 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-10, deposit 10000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7-9, 10
//     escrow  : 10000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. Rounds 1-2 on the cadence
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 1, sold 1000 FOO, swap out 998 BAR, max order fee rate 20 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234567980
//     escrow  : 9000 FOO, 998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 2, sold 1000 FOO, swap out 998 BAR, max order fee rate 20 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568040
//     escrow  : 8000 FOO, 1996 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Round 3 runs 35s late; the slot 25s later is skipped
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 3, sold 1000 FOO, swap out 998 BAR, max order fee rate 20 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568160
//     escrow  : 7000 FOO, 2994 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009] group is not executable || groupId(gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0) next execution at 1234568160, now 1234568100"
// [INFO] At t0+180 (25s after round 3) the group is not executable: ExecuteGroup rejected with 009
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009] group is not executable || groupId(gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0) next execution at 1234568160, now 1234568105"
// [INFO] At t0+185 (30s after round 3) the group is not executable: ExecuteGroup rejected with 009
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009] group is not executable || groupId(gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0) next execution at 1234568160, now 1234568155"
// [INFO] At t0+235 (80s after round 3) the group is not executable: ExecuteGroup rejected with 009
//
// [SCENARIO] 3. At the next slot the round executes
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 4, sold 1000 FOO, swap out 998 BAR, max order fee rate 20 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568220
//     escrow  : 6000 FOO, 3992 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 4. A full-interval gap (10000) skips the slot after any late round
// [INFO] SetMinExecutionGapRate 10000 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 5, sold 1000 FOO, swap out 998 BAR, max order fee rate 20 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568340
//     escrow  : 5000 FOO, 4990 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 6, sold 1000 FOO, swap out 998 BAR, max order fee rate 20 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568400
//     escrow  : 4000 FOO, 5988 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 5. The order kept its 10 rounds; a skipped slot is not a lost round
// [INFO] After 6 rounds the group still sells 1000 FOO per round, 4000 FOO in escrow
// [INFO] CancelOrder order #1 by alice
//     refund  : 4000 FOO
//     paid    : 5976 BAR to alice, 5976 BAR claimed in total, execution fee 11 BAR at 20 bps, completed
//     escrow  : 0 FOO, 12 BAR, pending execution fee 0 FOO / 11 BAR
//
// [SCENARIO] done
