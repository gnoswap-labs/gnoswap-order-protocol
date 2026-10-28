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
	h.SetExecutionFeeRate(0, cur, 30)
	h.SetProtocolFeeRate(0, cur, 100)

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
// [SCENARIO] 1. 2.5 intervals late: one round of the normal size
// [SCENARIO] 2. Exactly two intervals late, on a slot
// [SCENARIO] 3. Ten intervals late
// [SCENARIO] 4. A day late; the last round still sells only 1000
// [SCENARIO] 5. Claims: each order was paid for its rounds only
// [INFO] alice paid 4927 bob paid 1477 dust 2
// [SCENARIO] done
