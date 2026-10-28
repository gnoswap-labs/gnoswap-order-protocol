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
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=30
// [INFO] config protocolFeeRate=100
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-5 deposit=5000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-5]
// [INFO] escrow FOO=5000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=500 rounds=1-3 deposit=1500 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=6500 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=1500 swapOut=1496 routerFee=2 executionFee=4 protocolFee=14 orderOut=1478 next=1234567980
// [INFO] escrow FOO=5000 BAR=1478 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 1. 2.5 intervals late: one round of the normal size
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=1500 swapOut=1496 routerFee=2 executionFee=4 protocolFee=14 orderOut=1478 next=1234568160
// [INFO] escrow FOO=3500 BAR=2956 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 2. Exactly two intervals late, on a slot
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=1500 swapOut=1496 routerFee=2 executionFee=4 protocolFee=14 orderOut=1478 next=1234568340
// [INFO] escrow FOO=2000 BAR=4434 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 3. Ten intervals late
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234569000
// [INFO] escrow FOO=1000 BAR=5420 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 4. A day late; the last round still sells only 1000
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234655460
// [INFO] escrow FOO=0 BAR=6406 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 5. Claims: each order was paid for its rounds only
// [INFO] claim order=1 owner=alice paid=4927 claimedAmount=4927 debtX128=1676911504186384747947510065423753746052 status=completed
// [INFO] escrow FOO=0 BAR=1479 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=bob paid=1477 claimedAmount=1477 debtX128=1005874676618294097997735339568306833062 status=completed
// [INFO] escrow FOO=0 BAR=2 pendingProtocolFee=FOO:0,BAR:0
// [INFO] alice paid 4927 bob paid 1477 dust 2
// [SCENARIO] done
