// PKGPATH: gno.land/r/demo/main

// DCA order - SetExecutionFeeRate between rounds. A round charges one fee,
// the execution fee: floor(swapAmountOut * rate / 10000) at the rate in
// effect when it executes (0, 1%, 2.5%, the 10% maximum, 0), sent to
// protocol_fee with the router fee; the keeper earns nothing. A change never
// alters output already earned, and while GnoSwap protocol fee collection is
// halted the execution fee and the router fee are held pending and forwarded
// in full by the next round.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob := h.User("alice"), h.User("bob")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 8)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3_000, 8)
	g := h.ModelGroup(groupID)

	println("[SCENARIO] 1. Invalid rates and non-admin callers are rejected")
	testing.SetRealm(h.AdminRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-027] invalid execution fee rate", func() { dca.SetExecutionFeeRate(cross(cur), 1001) })
	h.Aborts("[GNOSWAP-ORDER-DCA-027]", func() { dca.SetExecutionFeeRate(cross(cur), -1) })
	testing.SetRealm(alice)
	h.Aborts("unauthorized", func() { dca.SetExecutionFeeRate(cross(cur), 100) })
	h.Eq(int64(15), h.Config().ExecutionFeeRate())

	println("[SCENARIO] 2. Each round collects exactly the rate in effect, all of it at protocol_fee")

	for i, rate := range []int64{0, 100, 250, 1000, 0} {
		claimableBefore := dca.GetClaimableAmount(aliceOrder.ID)

		testing.SetRealm(h.AdminRealm)
		h.SetExecutionFeeRate(0, cur, rate)
		h.Eq(claimableBefore, dca.GetClaimableAmount(aliceOrder.ID)) // earned output unchanged

		h.SkipToNext(groupID)

		r := h.Quote(groupID)
		h.Eq(r.SwapOut*rate/h.BPS, r.ExecutionFee)
		pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

		testing.SetRealm(h.KeeperRealm)

		_, out := h.Execute(0, cur, groupID)
		h.Eq(r.RouterFee+r.ExecutionFee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfBefore)
		h.Eq(r.SwapOut-r.ExecutionFee, out)
		h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))

		if rate == 1000 {
			h.Eq(r.SwapOut/10, r.ExecutionFee) // the 10% maximum
		}

		println(ufmt.Sprintf("[INFO] round %d rate %d swapOut %d executionFee %d routerFee %d out %d",
			i+1, rate, r.SwapOut, r.ExecutionFee, r.RouterFee, out))
	}

	println("[SCENARIO] 3. GnoSwap protocol fee halt: the 5% execution fee is held pending")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 500)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(groupID)

	r := h.Quote(groupID)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(r.ExecutionFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	println("[INFO] pending after the halted round:", r.ExecutionFee, "router pending:", r.RouterFee)

	println("[SCENARIO] 4. The unhalted round at 3% forwards the pending fees and its own")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 300)
	h.SetProtocolFeeHalted(0, cur, false)
	h.SkipToNext(groupID)

	r2 := h.Quote(groupID)
	pfBefore = h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(r.ExecutionFee+r.RouterFee+r2.ExecutionFee+r2.RouterFee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfBefore)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))

	println("[SCENARIO] 5. Claims pay the net output of every round")
	h.Eq(uint64(7), g.Round)
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 0)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Eq(int64(0), h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	println("[INFO] alice paid", aliceOrder.Paid, "bob paid", bobOrder.Paid, "dust", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=10000 rounds=1-8 deposit=80000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6 7-8]
// [INFO] escrow FOO=80000 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=3000 rounds=1-8 deposit=24000 next=1234567920
// [INFO] log order=2 logs=[1-3 4-6 7-8]
// [INFO] escrow FOO=104000 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 1. Invalid rates and non-admin callers are rejected
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-027] invalid execution fee rate"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-027]"
// [EXPECT] abort contains="unauthorized"
// [SCENARIO] 2. Each round collects exactly the rate in effect, all of it at protocol_fee
// [INFO] config executionFeeRate=0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=13000 swapOut=12967 routerFee=19 executionFee=0 orderOut=12967 next=1234567980
// [INFO] escrow FOO=91000 BAR=12967 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 1 rate 0 swapOut 12967 executionFee 0 routerFee 19 out 12967
// [INFO] config executionFeeRate=100
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=13000 swapOut=12954 routerFee=19 executionFee=129 orderOut=12825 next=1234568040
// [INFO] escrow FOO=78000 BAR=25792 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 2 rate 100 swapOut 12954 executionFee 129 routerFee 19 out 12825
// [INFO] config executionFeeRate=250
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=13000 swapOut=12940 routerFee=19 executionFee=323 orderOut=12617 next=1234568100
// [INFO] escrow FOO=65000 BAR=38409 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 3 rate 250 swapOut 12940 executionFee 323 routerFee 19 out 12617
// [INFO] config executionFeeRate=1000
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=13000 swapOut=12927 routerFee=19 executionFee=1292 orderOut=11635 next=1234568160
// [INFO] escrow FOO=52000 BAR=50044 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 4 rate 1000 swapOut 12927 executionFee 1292 routerFee 19 out 11635
// [INFO] config executionFeeRate=0
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=13000 swapOut=12914 routerFee=19 executionFee=0 orderOut=12914 next=1234568220
// [INFO] escrow FOO=39000 BAR=62958 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 5 rate 0 swapOut 12914 executionFee 0 routerFee 19 out 12914
// [SCENARIO] 3. GnoSwap protocol fee halt: the 5% execution fee is held pending
// [INFO] config executionFeeRate=500
// [INFO] halt protocolFee=true
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=13000 swapOut=12901 routerFee=19 executionFee=645 orderOut=12256 next=1234568280
// [INFO] escrow FOO=26000 BAR=75859 pendingExecutionFee=FOO:0,BAR:645
// [INFO] pending after the halted round: 645 router pending: 19
// [SCENARIO] 4. The unhalted round at 3% forwards the pending fees and its own
// [INFO] config executionFeeRate=300
// [INFO] halt protocolFee=false
// [INFO] round group=FOO>BAR:60:0 round=7 executor=keeper amountIn=13000 swapOut=12888 routerFee=19 executionFee=386 orderOut=12502 next=1234568340
// [INFO] escrow FOO=13000 BAR=87716 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 5. Claims pay the net output of every round
// [INFO] config executionFeeRate=0
// [INFO] round group=FOO>BAR:60:0 round=8 executor=keeper amountIn=13000 swapOut=12874 routerFee=19 executionFee=0 orderOut=12874 next=1234568400
// [INFO] escrow FOO=0 BAR=100590 pendingExecutionFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=77376 claimedAmount=77376 debtX128=2633000252967476926136988597043197260793 status=completed
// [INFO] escrow FOO=0 BAR=23214 pendingExecutionFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=bob paid=23213 claimedAmount=23213 debtX128=2633000252967476926136988597043197260793 status=completed
// [INFO] escrow FOO=0 BAR=1 pendingExecutionFee=FOO:0,BAR:0
// [INFO] alice paid 77376 bob paid 23213 dust 1
// [SCENARIO] done
