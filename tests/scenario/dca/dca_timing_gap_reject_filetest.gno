// PKGPATH: gno.land/r/demo/main

// DCA order - minimum execution gap (default minExecutionGapRate 5000, half
// an interval). After a late round, an ExecuteGroup sooner than the gap, or
// before the next slot at least a gap away, fails with
// [GNOSWAP-ORDER-DCA-010] and changes nothing. A full-interval gap skips the
// slot after any late round. Skipped slots do not cost the order a round.

package main

import (
	"strings"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 20)
	h.Eq(int64(5000), h.Config().MinExecutionGapRate())

	alice := h.User("alice")
	testing.SetRealm(alice)

	order := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 10)
	g := h.ModelGroup(groupID)

	println("[SCENARIO] 1. Rounds 1-2 on the cadence")
	h.SkipToNext(groupID)
	t0 := h.Now()
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(t0+60, g.Next)
	h.SkipTo(t0 + 60)
	h.Execute(0, cur, groupID)
	h.Eq(t0+120, g.Next)

	println("[SCENARIO] 2. Round 3 runs 35s late; the slot 25s later is skipped")
	h.SkipTo(t0 + 155)
	h.Execute(0, cur, groupID)
	h.Eq(t0+240, g.Next) // without the gap: t0+180, only 25s later

	for _, at := range []int64{t0 + 180, t0 + 185, t0 + 235} {
		h.SkipTo(at)
		h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))
		h.Ok(strings.Contains(dca.GetExecutionQuote(groupID), `"executable":false`), "not executable before the slot")

		msg := ufmt.Sprintf("[GNOSWAP-ORDER-DCA-010] group is not executable || groupId(%s) next execution at %d, now %d", groupID, t0+240, at)
		h.Aborts(msg, func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
		h.CheckAll()
		println("[INFO] t0 +", at-t0, "(", at-(t0+155), "s after round 3): rejected with 010")
	}

	println("[SCENARIO] 3. At the next slot the round executes")
	h.SkipTo(t0 + 240)
	h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1000), in)
	h.Eq(t0+300, g.Next)

	println("[SCENARIO] 4. A full-interval gap (10000) skips the slot after any late round")
	testing.SetRealm(h.AdminRealm)
	h.SetMinExecutionGapRate(0, cur, 10_000)
	h.SkipTo(t0 + 305) // 5s late
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(t0+420, g.Next) // t0+360 is only 55s away
	h.SkipTo(t0 + 360)
	h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	h.CheckAll()
	h.SkipTo(t0 + 420)
	h.Execute(0, cur, groupID)

	println("[SCENARIO] 5. The order kept its 10 rounds; a skipped slot is not a lost round")
	h.Eq(uint64(6), g.Round) // rounds at t0, +60, +155, +240, +305, +420
	h.Eq(int64(1000), g.OrderAmount())
	h.Eq(int64(4000), h.Escrow(h.FooPath))
	testing.SetRealm(alice)
	h.Cancel(0, cur, order)
	h.Eq(int64(4000), order.Refunded)

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Rounds 1-2 on the cadence
// [SCENARIO] 2. Round 3 runs 35s late; the slot 25s later is skipped
// [INFO] t0 + 180 ( 25 s after round 3): rejected with 010
// [INFO] t0 + 185 ( 30 s after round 3): rejected with 010
// [INFO] t0 + 235 ( 80 s after round 3): rejected with 010
// [SCENARIO] 3. At the next slot the round executes
// [SCENARIO] 4. A full-interval gap (10000) skips the slot after any late round
// [SCENARIO] 5. The order kept its 10 rounds; a skipped slot is not a lost round
// [SCENARIO] done
