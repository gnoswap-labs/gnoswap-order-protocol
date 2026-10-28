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
	h.SetExecutionFeeRate(0, cur, 30)
	h.SetProtocolFeeRate(0, cur, 100)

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
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=30
// [INFO] config protocolFeeRate=100
// [SCENARIO] 1. 90s is not allowed yet
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] abort contains="unauthorized"
// [SCENARIO] 2. Admin adds 90s; invalid and duplicate intervals are rejected
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [SCENARIO] 3. A 90s order creates a new group at its own first slot
// [INFO] create order=1 owner=alice group=FOO>BAR:90:0 amountPerExecution=1000 rounds=1-3 deposit=3000 next=1234567890
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=3000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=2000 rounds=1-3 deposit=6000 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=9000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] 90s first slot 1234567890 60s first slot 1234567920
// [SCENARIO] 4. Both groups run on their own cadence until the orders end
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [INFO] round group=FOO>BAR:90:0 round=1 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234567980
// [INFO] escrow FOO=8000 BAR=986 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567890 group 90 round 1 in 1000
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=2000 swapOut=1996 routerFee=2 executionFee=5 protocolFee=19 orderOut=1972 next=1234567980
// [INFO] escrow FOO=6000 BAR=2958 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567920 group 60 round 1 in 2000
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=2000 swapOut=1996 routerFee=2 executionFee=5 protocolFee=19 orderOut=1972 next=1234568040
// [INFO] escrow FOO=4000 BAR=4930 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567980 group 60 round 2 in 2000
// [INFO] round group=FOO>BAR:90:0 round=2 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234568070
// [INFO] escrow FOO=3000 BAR=5916 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567980 group 90 round 2 in 1000
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=2000 swapOut=1995 routerFee=2 executionFee=5 protocolFee=19 orderOut=1971 next=1234568100
// [INFO] escrow FOO=1000 BAR=7887 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568040 group 60 round 3 in 2000
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [INFO] round group=FOO>BAR:90:0 round=3 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234568160
// [INFO] escrow FOO=0 BAR=8873 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568070 group 90 round 3 in 1000
// [SCENARIO] 5. Both orders are paid exactly
// [INFO] claim order=1 owner=alice paid=2957 claimedAmount=2957 debtX128=1006555241352135974924662088783170369485 status=completed
// [INFO] escrow FOO=0 BAR=5916 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=bob paid=5914 claimedAmount=5914 debtX128=1006385100168675505692930401479454485379 status=completed
// [INFO] escrow FOO=0 BAR=2 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:90:0 paid 2957 pro-rata floor 2958
// [INFO] order 2 group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0 paid 5914 pro-rata floor 5915
// [SCENARIO] done
