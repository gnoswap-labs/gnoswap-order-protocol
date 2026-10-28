// PKGPATH: gno.land/r/demo/main

// DCA order - the keeper's amountOutMin. A floor quoted for expectedAmountIn
// is rescaled to the group orderAmount at inclusion: after a join (larger
// round) a floor below the scaled quote passes, and after a cancel (smaller
// round) the exact quote for the larger round passes only because it is
// scaled down. expectedAmountIn 0 disables scaling; negative inputs are
// rejected with [GNOSWAP-ORDER-DCA-004] and change nothing.
// A floor above the real output reverts inside the router; a chain reverts
// that transaction (checked with state queries in
// tests/integration/testdata/dca_revert_atomicity.txtar), but filetest
// revive would keep the writes made before the abort, so it is not run here.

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

	alice, bob, carol := h.User("alice"), h.User("bob"), h.User("carol")
	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 200_000, 4)
	h.SkipToNext(groupID)

	println("[SCENARIO] 1. Negative inputs are rejected before any write")
	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.ExecuteGroup(cross(cur), groupID, -1, 0) })
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, -1) })
	h.CheckAll()

	println("[SCENARIO] 2. A join between quote and inclusion: the floor scales up")

	q := h.Quote(groupID) // 200_000 in
	floor := q.SwapOut * 99 / 100

	testing.SetRealm(bob)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100_000, 3) // round is now 300_000

	scaled := (floor*300_000 + 200_000 - 1) / 200_000
	r := h.Quote(groupID)
	h.Ok(r.SwapOut >= scaled, "the larger round still clears the scaled floor")
	h.Ok(r.SwapOut < q.SwapOut*3/2, "price impact: 1.5x input yields less than 1.5x output")
	testing.SetRealm(h.KeeperRealm)
	in, _ := h.ExecuteWith(0, cur, groupID, 200_000, floor)
	h.Eq(int64(300_000), in)
	println("[INFO] quoted", q.SwapOut, "for 200000; floor", floor, "scaled", scaled, "real", r.SwapOut, "for 300000")

	println("[SCENARIO] 3. A cancel between quote and inclusion: the exact larger-round quote scales down")
	h.SkipToNext(groupID)
	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 150_000, 2) // round 450_000
	q = h.Quote(groupID)

	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder) // round back to 300_000

	r = h.Quote(groupID)
	h.Ok(r.SwapOut < q.SwapOut, "unscaled, the 450_000 quote would exceed the 300_000 output")
	testing.SetRealm(h.KeeperRealm)
	h.ExecuteWith(0, cur, groupID, 450_000, q.SwapOut)
	println("[INFO] quoted", q.SwapOut, "for 450000; scaled", (q.SwapOut*300_000+450_000-1)/450_000, "real", r.SwapOut, "for 300000")

	println("[SCENARIO] 4. The exact quote for the same input passes; expectedAmountIn 0 disables scaling")
	h.SkipToNext(groupID)
	r = h.Quote(groupID)
	h.ExecuteWith(0, cur, groupID, r.AmountIn, r.SwapOut)
	h.SkipToNext(groupID)
	r = h.Quote(groupID)
	h.ExecuteWith(0, cur, groupID, 0, r.SwapOut)

	println("[SCENARIO] done")
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config protocolFeeRate=100
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=200000 rounds=1-4 deposit=800000 next=1234567920
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=800000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 1. Negative inputs are rejected before any write
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-004]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-004]"
// [SCENARIO] 2. A join between quote and inclusion: the floor scales up
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=100000 rounds=1-3 deposit=300000 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=1100000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=300000 swapOut=295909 routerFee=444 executionFee=443 protocolFee=2959 orderOut=292507 next=1234567980
// [INFO] escrow FOO=800000 BAR=292507 pendingProtocolFee=FOO:0,BAR:0
// [INFO] quoted 198043 for 200000; floor 196062 scaled 294093 real 295909 for 300000
// [SCENARIO] 3. A cancel between quote and inclusion: the exact larger-round quote scales down
// [INFO] create order=3 owner=carol group=FOO>BAR:60:0 amountPerExecution=150000 rounds=2-3 deposit=300000 next=1234567980
// [INFO] log order=3 logs=[2-3]
// [INFO] escrow FOO=1100000 BAR=292507 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=3 owner=carol refund=300000 paid=0 claimedAmount=0
// [INFO] escrow FOO=800000 BAR=292507 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=300000 swapOut=289088 routerFee=434 executionFee=433 protocolFee=2890 orderOut=285765 next=1234568040
// [INFO] escrow FOO=500000 BAR=578272 pendingProtocolFee=FOO:0,BAR:0
// [INFO] quoted 431148 for 450000; scaled 287432 real 289088 for 300000
// [SCENARIO] 4. The exact quote for the same input passes; expectedAmountIn 0 disables scaling
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=300000 swapOut=282500 routerFee=424 executionFee=423 protocolFee=2825 orderOut=279252 next=1234568100
// [INFO] escrow FOO=200000 BAR=857524 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=200000 swapOut=184784 routerFee=277 executionFee=277 protocolFee=1847 orderOut=182660 next=1234568160
// [INFO] escrow FOO=0 BAR=1040184 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] done
