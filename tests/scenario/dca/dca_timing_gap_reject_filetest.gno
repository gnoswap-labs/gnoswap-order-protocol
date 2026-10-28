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
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=20
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-10 deposit=10000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6 7-9 10]
// [INFO] escrow FOO=10000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 1. Rounds 1-2 on the cadence
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234567980
// [INFO] escrow FOO=9000 BAR=995 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234568040
// [INFO] escrow FOO=8000 BAR=1990 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. Round 3 runs 35s late; the slot 25s later is skipped
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234568160
// [INFO] escrow FOO=7000 BAR=2985 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010] group is not executable || groupId(gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0) next execution at 1234568160, now 1234568100"
// [INFO] t0 + 180 ( 25 s after round 3): rejected with 010
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010] group is not executable || groupId(gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0) next execution at 1234568160, now 1234568105"
// [INFO] t0 + 185 ( 30 s after round 3): rejected with 010
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010] group is not executable || groupId(gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0) next execution at 1234568160, now 1234568155"
// [INFO] t0 + 235 ( 80 s after round 3): rejected with 010
// [SCENARIO] 3. At the next slot the round executes
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234568220
// [INFO] escrow FOO=6000 BAR=3980 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 4. A full-interval gap (10000) skips the slot after any late round
// [INFO] config minExecutionGapRate=10000
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234568340
// [INFO] escrow FOO=5000 BAR=4975 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234568400
// [INFO] escrow FOO=4000 BAR=5970 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 5. The order kept its 10 rounds; a skipped slot is not a lost round
// [INFO] cancel order=1 owner=alice refund=4000 paid=5969 claimedAmount=5969
// [INFO] escrow FOO=0 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] done
