// PKGPATH: gno.land/r/demo/main

// DCA order - AddAllowedInterval: an order with a newly allowed interval
// (90s) creates its own group, waits for its own first slot, runs on its
// own cadence next to the 60s group of the same pair, and is paid exactly.
// Invalid or duplicate intervals and non-admin callers are rejected.

package main

import (
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	minuteID = h.FooBar(h.Minute)
	id90     = h.FooBar(90)
)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)

	println("[SCENARIO] 1. 90s is not allowed yet")

	alice, bob := h.User("alice"), h.User("bob")
	testing.SetRealm(alice)
	h.Fund(0, cur, h.FooPath, 3000)
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, 90, 0, 1000, 3) })
	h.Aborts("unauthorized", func() { dca.AddAllowedInterval(cross(cur), 90) })

	println("[SCENARIO] 2. Admin adds 90s; invalid and duplicate intervals are rejected")
	testing.SetRealm(h.AdminRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 59) })
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 365*h.Day+1) })
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), h.Minute) })
	dca.AddAllowedInterval(cross(cur), 90)
	h.Eq("[60 90 3600 86400 604800 2592000]", h.JoinInt64s(h.Config().AllowedIntervals()))
	h.Eq(int64(90), h.Config().SlotStep(90)) // one slot per interval by default

	println("[SCENARIO] 3. A 90s order creates a new group at its own first slot")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, 90, 0, 1000, 3)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2000, 3)
	h.Eq(minuteID+","+id90, h.GroupIDs(10))

	group90 := h.MustGroup(dca.GetGroup(id90))
	h.Eq(int64(1000), group90.OrderAmount())
	h.Eq(int64(90), group90.Interval())
	h.Eq(int64(0), group90.NextExecutionTimestamp()%90)
	println("[INFO] 90s first slot", group90.NextExecutionTimestamp(), "60s first slot",
		h.MustGroup(dca.GetGroup(minuteID)).NextExecutionTimestamp())

	println("[SCENARIO] 4. Both groups run on their own cadence until the orders end")

	g60, g90 := h.ModelGroup(minuteID), h.ModelGroup(id90)
	testing.SetRealm(h.KeeperRealm)

	for g60.OrderAmount() > 0 || g90.OrderAmount() > 0 {
		next := g60.Next
		if g60.OrderAmount() == 0 || (g90.OrderAmount() > 0 && g90.Next < next) {
			next = g90.Next
		}

		h.SkipTo(next)

		for _, g := range []*h.Group{g60, g90} {
			if g.OrderAmount() > 0 && g.Next == next {
				in, _ := h.Execute(0, cur, g.ID)
				println("[INFO] t", next, "group", g.Interval, "round", g.Round, "in", in)
			} else if g.OrderAmount() > 0 {
				h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), g.ID, 0, 0) })
			}
		}
	}

	h.Eq(uint64(3), g60.Round)
	h.Eq(uint64(3), g90.Round)

	println("[SCENARIO] 5. Both orders are paid exactly")
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)

	for _, o := range []*h.Order{aliceOrder, bobOrder} {
		h.Ok(!h.OrderExists(o.ID), "completed")
		println("[INFO] order", o.ID, "group", o.GroupID, "paid", o.Paid, "pro-rata floor", o.FloorSum)
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	println("[SCENARIO] done")
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [SCENARIO] 1. 90s is not allowed yet
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] reverted with "unauthorized"
// [SCENARIO] 2. Admin adds 90s; invalid and duplicate intervals are rejected
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [SCENARIO] 3. A 90s order creates a new group at its own first slot
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 90s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:90:0, rounds 1-3, deposit 3000 FOO, next round at 1234567890
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 6000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 9000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] 90s first slot 1234567890 60s first slot 1234567920
// [SCENARIO] 4. Both groups run on their own cadence until the orders end
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 1, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234567980
//     escrow  : 8000 FOO, 988 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] t 1234567890 group 90 round 1 in 1000
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 1, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1977 BAR, next round at 1234567980
//     escrow  : 6000 FOO, 2965 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] t 1234567920 group 60 round 1 in 2000
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 2, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1977 BAR, next round at 1234568040
//     escrow  : 4000 FOO, 4942 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] t 1234567980 group 60 round 2 in 2000
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 2, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234568070
//     escrow  : 3000 FOO, 5930 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] t 1234567980 group 90 round 2 in 1000
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1995
//     round   : 3, sold 2000 FOO, swap out 1995 BAR, router fee 2 BAR, execution fee 19 BAR
//     orders  : receive 1976 BAR, next round at 1234568100
//     escrow  : 1000 FOO, 7906 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] t 1234568040 group 60 round 3 in 2000
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 3, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234568160
//     escrow  : 0 FOO, 8894 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] t 1234568070 group 90 round 3 in 1000
// [SCENARIO] 5. Both orders are paid exactly
// [INFO] Claim order #1 by alice
//     paid    : 2963 BAR to alice, 2963 BAR claimed in total, completed
//     escrow  : 0 FOO, 5931 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 5929 BAR to bob, 5929 BAR claimed in total, completed
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 1 group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:90:0 paid 2963 pro-rata floor 2964
// [INFO] order 2 group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0 paid 5929 pro-rata floor 5930
// [SCENARIO] done
