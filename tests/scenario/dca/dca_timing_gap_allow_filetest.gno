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
	h.SetProtocolFeeRate(0, cur, 100)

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
// [INFO] keeper granted=keeper
// [INFO] config protocolFeeRate=100
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=2000 rounds=1-10 deposit=20000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6 7-9 10]
// [INFO] escrow FOO=20000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=2000 swapOut=1996 routerFee=2 executionFee=2 protocolFee=19 orderOut=1975 next=1234567980
// [INFO] escrow FOO=18000 BAR=1975 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 1. 30s late: the next slot is exactly half an interval away and runs
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=2000 swapOut=1996 routerFee=2 executionFee=2 protocolFee=19 orderOut=1975 next=1234568040
// [INFO] escrow FOO=16000 BAR=3950 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=2000 swapOut=1996 routerFee=2 executionFee=2 protocolFee=19 orderOut=1975 next=1234568100
// [INFO] escrow FOO=14000 BAR=5925 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. 25s late: the next slot is 35s away and runs
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=2000 swapOut=1995 routerFee=2 executionFee=2 protocolFee=19 orderOut=1974 next=1234568160
// [INFO] escrow FOO=12000 BAR=7899 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=2000 swapOut=1995 routerFee=2 executionFee=2 protocolFee=19 orderOut=1974 next=1234568220
// [INFO] escrow FOO=10000 BAR=9873 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 3. Gap rate 0: a round 55s late is followed 5s later
// [INFO] config minExecutionGapRate=0
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=2000 swapOut=1995 routerFee=2 executionFee=2 protocolFee=19 orderOut=1974 next=1234568280
// [INFO] escrow FOO=8000 BAR=11847 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=7 executor=keeper amountIn=2000 swapOut=1994 routerFee=2 executionFee=2 protocolFee=19 orderOut=1973 next=1234568340
// [INFO] escrow FOO=6000 BAR=13820 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 4. Gap rate 2500 (15s): 45s late runs again 15s later, 50s late skips a slot
// [INFO] config minExecutionGapRate=2500
// [INFO] round group=FOO>BAR:60:0 round=8 executor=keeper amountIn=2000 swapOut=1994 routerFee=2 executionFee=2 protocolFee=19 orderOut=1973 next=1234568400
// [INFO] escrow FOO=4000 BAR=15793 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=9 executor=keeper amountIn=2000 swapOut=1994 routerFee=2 executionFee=2 protocolFee=19 orderOut=1973 next=1234568460
// [INFO] escrow FOO=2000 BAR=17766 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=10 executor=keeper amountIn=2000 swapOut=1994 routerFee=2 executionFee=2 protocolFee=19 orderOut=1973 next=1234568580
// [INFO] escrow FOO=0 BAR=19739 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 5. Every round sold exactly the order amount
// [INFO] claim order=1 owner=alice paid=19738 claimedAmount=19738 debtX128=3358416820326202165151775688047836362961 status=completed
// [INFO] escrow FOO=0 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [INFO] alice paid 19738 over 10 rounds; pro-rata floor 19739
// [SCENARIO] done
