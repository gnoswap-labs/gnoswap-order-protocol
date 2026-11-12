// PKGPATH: gno.land/r/demo/main

// DCA order - AddAllowedInterval: an order with a newly allowed interval
// (90s) creates its own group, waits for its own first slot, runs on its
// own cadence next to the 60s group of the same pair, and is paid exactly.
// Invalid or duplicate intervals and non-admin callers are rejected.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	minuteID = h.FooBar(h.Minute)
	id90     = h.FooBar(90)

	alice, bob           runtime.Realm
	aliceOrder, bobOrder *h.Order
)

func main(cur realm) {
	setup(cur)
	rejectUnallowedInterval(cur)
	addNinetySecondInterval(cur)
	createNinetySecondGroup(cur)
	runBothCadences(cur)
	payBothOrders(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)
	println()
}

func rejectUnallowedInterval(cur realm) {
	println("[SCENARIO] 1. 90s is not allowed yet")

	alice, bob = h.User("alice"), h.User("bob")
	testing.SetRealm(alice)
	h.Fund(0, cur, h.FooPath, 3000)
	h.Info("CreateOrder by alice: interval 90s, 1000 FOO per round, 3 rounds")
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, 90, 0, 1000, 3) })
	h.Info("AddAllowedInterval 90s by alice (not admin)")
	h.Aborts("unauthorized", func() { dca.AddAllowedInterval(cross(cur), 90) })
	println()
}

func addNinetySecondInterval(cur realm) {
	println("[SCENARIO] 2. Admin adds 90s; invalid and duplicate intervals are rejected")
	testing.SetRealm(h.AdminRealm)
	h.Info("AddAllowedInterval 59s by admin (below the minimum)")
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 59) })
	h.Info("AddAllowedInterval 31536001s by admin (above one year)")
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 365*h.Day+1) })
	h.Info("AddAllowedInterval 60s by admin (already allowed)")
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), h.Minute) })

	dca.AddAllowedInterval(cross(cur), 90)

	intervals := h.JoinInt64s(h.Config().AllowedIntervals())
	h.Eq("[60 90 3600 86400 604800 2592000]", intervals)
	h.Eq(int64(90), h.Config().SlotStep(90)) // one slot per interval by default
	h.Info("AddAllowedInterval 90s by admin")
	h.Detail("result", "allowed intervals "+intervals+", slot step of 90s is "+ufmt.Sprintf("%ds", h.Config().SlotStep(90)))
	println()
}

func createNinetySecondGroup(cur realm) {
	println("[SCENARIO] 3. A 90s order creates a new group at its own first slot")
	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, 90, 0, 1000, 3)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2000, 3)
	h.Eq(minuteID+","+id90, h.GroupIDs(10))

	group90 := h.MustGroup(dca.GetGroup(id90))
	h.Eq(int64(1000), group90.OrderAmount())
	h.Eq(int64(90), group90.Interval())
	h.Eq(int64(0), group90.NextExecutionTimestamp()%90)
	h.Info("GetGroups: FOO>BAR:60:0, FOO>BAR:90:0")
	h.Detail("90s", ufmt.Sprintf("orderAmount %d FOO, first round at %d", group90.OrderAmount(), group90.NextExecutionTimestamp()))
	h.Detail("60s", ufmt.Sprintf("first round at %d", h.MustGroup(dca.GetGroup(minuteID)).NextExecutionTimestamp()))
	println()
}

func runBothCadences(cur realm) {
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
				h.Info(ufmt.Sprintf("At %d the %ds group ran round %d with %d FOO", next, g.Interval, g.Round, in))
			} else if g.OrderAmount() > 0 {
				h.Info(ufmt.Sprintf("ExecuteGroup %s by keeper at %d (not due)", h.Label(g.ID), next))
				h.Aborts("[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), g.ID, 0, 0, 0) })
			}
		}
	}

	h.Eq(uint64(3), g60.Round)
	h.Eq(uint64(3), g90.Round)
	println()
}

func payBothOrders(cur realm) {
	println("[SCENARIO] 5. Both orders are paid exactly")
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)

	for _, o := range []*h.Order{aliceOrder, bobOrder} {
		h.Ok(!h.OrderExists(o.ID), "completed")
		h.Info(ufmt.Sprintf("Order #%d in %s: paid %d BAR (pro-rata floor %d BAR)", o.ID, h.Label(o.GroupID), o.Paid, o.FloorSum))
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
//
// [SCENARIO] 1. 90s is not allowed yet
// [INFO] CreateOrder by alice: interval 90s, 1000 FOO per round, 3 rounds
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] AddAllowedInterval 90s by alice (not admin)
// [EXPECT] reverted with "unauthorized"
//
// [SCENARIO] 2. Admin adds 90s; invalid and duplicate intervals are rejected
// [INFO] AddAllowedInterval 59s by admin (below the minimum)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] AddAllowedInterval 31536001s by admin (above one year)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] AddAllowedInterval 60s by admin (already allowed)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] AddAllowedInterval 90s by admin
//     result  : allowed intervals [60 90 3600 86400 604800 2592000], slot step of 90s is 90s
//
// [SCENARIO] 3. A 90s order creates a new group at its own first slot
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 90s, slot offset 0, 1000 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #1 in FOO>BAR:90:0, rounds 1-3, deposit 3000 FOO, next round at 1234567890
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 6000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 9000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetGroups: FOO>BAR:60:0, FOO>BAR:90:0
//     90s     : orderAmount 1000 FOO, first round at 1234567890
//     60s     : first round at 1234567920
//
// [SCENARIO] 4. Both groups run on their own cadence until the orders end
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper at 1234567890 (not due)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 1, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234567980
//     escrow  : 8000 FOO, 998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567890 the 90s group ran round 1 with 1000 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1998
//     round   : 1, sold 2000 FOO, swap out 1998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1998 BAR before their execution fees, next round at 1234567980
//     escrow  : 6000 FOO, 2996 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567920 the 60s group ran round 1 with 2000 FOO
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper at 1234567920 (not due)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1998
//     round   : 2, sold 2000 FOO, swap out 1998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1998 BAR before their execution fees, next round at 1234568040
//     escrow  : 4000 FOO, 4994 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980 the 60s group ran round 2 with 2000 FOO
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 2, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568070
//     escrow  : 3000 FOO, 5992 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980 the 90s group ran round 2 with 1000 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1997
//     round   : 3, sold 2000 FOO, swap out 1997 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1997 BAR before their execution fees, next round at 1234568100
//     escrow  : 1000 FOO, 7989 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568040 the 60s group ran round 3 with 2000 FOO
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper at 1234568040 (not due)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:90:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 3, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568160
//     escrow  : 0 FOO, 8987 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568070 the 90s group ran round 3 with 1000 FOO
//
// [SCENARIO] 5. Both orders are paid exactly
// [INFO] Claim order #1 by alice
//     paid    : 2964 BAR to alice, 2964 BAR claimed in total, execution fee 29 BAR at 100 bps, completed
//     escrow  : 0 FOO, 6023 BAR, pending execution fee 0 FOO / 29 BAR
// [INFO] Claim order #2 by bob
//     paid    : 5933 BAR to bob, 5933 BAR claimed in total, execution fee 59 BAR at 100 bps, completed
//     escrow  : 0 FOO, 90 BAR, pending execution fee 0 FOO / 88 BAR
// [INFO] Order #1 in FOO>BAR:90:0: paid 2964 BAR (pro-rata floor 2994 BAR)
// [INFO] Order #2 in FOO>BAR:60:0: paid 5933 BAR (pro-rata floor 5993 BAR)
//
// [SCENARIO] done
