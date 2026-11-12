// PKGPATH: gno.land/r/demo/main

// DCA order - per-order execution fee rate. Each order snapshots the rate in
// effect when it is created and keeps it for its lifetime: equal orders of
// one group created at 15 bps and at 300 bps accrue the same gross output and
// pay their own rates when paid out. Frequent small claims cannot round the
// fee away, because it is charged on the order's cumulative gross output.
// A round checks each order's output after the order's own rate, and the
// quote's maximum rate follows the orders still selling. Fees of payouts after the last round of an
// output token stay pending until CollectPendingExecutionFee forwards them.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob, carol runtime.Realm
)

func main(cur realm) {
	setup(cur)
	ordersKeepTheirRate(cur)
	frequentClaimsPayTheCumulativeFee(cur)
	maxRateFollowsSellingOrders(cur)
	collectFeesWithoutRounds(cur)
	checkEachOrderAtItsOwnRate(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob, carol = h.User("alice"), h.User("bob"), h.User("carol")

	println()
}

func ordersKeepTheirRate(cur realm) {
	println("[SCENARIO] 1. Orders keep the rate they were created with")

	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 2)

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 300)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 2)

	h.Eq(int64(15), aliceOrder.Rate)
	h.Eq(int64(300), bobOrder.Rate)
	h.Eq(int64(300), h.ModelGroup(groupID).MaxRate())

	// Lowering the rate leaves both orders as they are.
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 0)
	h.Eq(int64(15), h.MustOrder(dca.GetOrder(aliceOrder.ID)).ExecutionFeeRate())
	h.Eq(int64(300), h.MustOrder(dca.GetOrder(bobOrder.ID)).ExecutionFeeRate())

	for round := 0; round < 2; round++ {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)
	}

	// Equal orders accrue equal gross output and pay their own rates.
	h.Eq(aliceOrder.OwedGross(), bobOrder.OwedGross())

	gross := aliceOrder.OwedGross()
	aliceFee := gross * 15 / h.BPS
	bobFee := gross * 300 / h.BPS
	h.Eq(aliceFee, aliceOrder.OwedFee())
	h.Eq(bobFee, bobOrder.OwedFee())

	pendingBefore := dca.GetPendingExecutionFeeAmount(h.BarPath)

	testing.SetRealm(alice)
	h.Eq(gross-aliceFee, h.Claim(0, cur, aliceOrder))

	testing.SetRealm(bob)
	h.Eq(gross-bobFee, h.Claim(0, cur, bobOrder))

	h.Eq(pendingBefore+aliceFee+bobFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Info(ufmt.Sprintf("Both orders accrued %d BAR: alice paid %d BAR at 15 bps, bob paid %d BAR at 300 bps", gross, aliceFee, bobFee))
	println()
}

func frequentClaimsPayTheCumulativeFee(cur realm) {
	println("[SCENARIO] 2. Claiming every round still pays the fee of the whole output")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 15)

	// About 600 BAR a round: 15 bps of one round is below one unit.
	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 600, 6)

	perRoundFee := int64(0)
	gross := int64(0)

	for round := 0; round < 6; round++ {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)

		roundGross := carolOrder.OwedGross()
		perRoundFee += roundGross * 15 / h.BPS
		gross += roundGross

		testing.SetRealm(carol)
		h.Claim(0, cur, carolOrder)
	}

	h.Ok(!carolOrder.Active, "the order completes")
	h.Eq(int64(0), perRoundFee)
	h.Eq(gross*15/h.BPS, carolOrder.Fee)
	h.Ok(carolOrder.Fee > 0, "the cumulative fee is charged")
	h.Eq(gross-carolOrder.Fee, carolOrder.Paid)
	h.Info(ufmt.Sprintf("Six claims of %d BAR in total: per-claim rounding would charge %d BAR, the cumulative fee is %d BAR",
		gross, perRoundFee, carolOrder.Fee))
	println()
}

func maxRateFollowsSellingOrders(cur realm) {
	println("[SCENARIO] 3. The quote's maximum fee rate follows the orders still selling")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 1000)

	testing.SetRealm(alice)

	highOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 1)
	h.Eq(int64(1000), h.ModelGroup(groupID).MaxRate())

	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	// The finished order no longer sells, though it is still unclaimed.
	h.Eq(int64(0), h.ModelGroup(groupID).OrderAmount())
	h.Ok(highOrder.Active, "the finished order is unclaimed")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 0)

	// Next to a feeless 1000-unit order, a feeless 2-unit order is credited
	// one gross unit: enough at its own 0 bps rate.
	testing.SetRealm(carol)

	feelessLargeOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 1)

	testing.SetRealm(bob)

	feelessOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2, 1)
	h.Eq(int64(0), h.ModelGroup(groupID).MaxRate())

	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	testing.SetRealm(alice)
	h.Claim(0, cur, highOrder)
	h.Eq((highOrder.Paid+highOrder.Fee)*1000/h.BPS, highOrder.Fee)

	testing.SetRealm(carol)
	h.Claim(0, cur, feelessLargeOrder)

	testing.SetRealm(bob)
	h.Claim(0, cur, feelessOrder)
	h.Ok(feelessOrder.Paid >= 1, "the feeless order is paid output")
	h.Eq(int64(0), feelessOrder.Fee)
	h.Info(ufmt.Sprintf("The 1000 bps order paid %d BAR of fee; after it stopped selling the maximum rate fell to 0 bps and the feeless 2-unit order was paid %d BAR",
		highOrder.Fee, feelessOrder.Paid))
	println()
}

func collectFeesWithoutRounds(cur realm) {
	println("[SCENARIO] 4. Payout fees after the last round wait for CollectPendingExecutionFee")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 200)

	testing.SetRealm(alice)

	lastOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 1)

	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))

	// The claim keeps its fee pending: no later round sells for BAR.
	testing.SetRealm(alice)
	h.Claim(0, cur, lastOrder)
	h.Eq(lastOrder.Fee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(int64(0), h.ModelGroup(groupID).OrderAmount())

	// While GnoSwap halts protocol fee collection it stays pending.
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)

	testing.SetRealm(carol)
	h.CollectPending(0, cur, h.BarPath)
	h.Eq(lastOrder.Fee, dca.GetPendingExecutionFeeAmount(h.BarPath))

	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, false)

	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(carol)

	forwarded, pending := h.CollectPending(0, cur, h.BarPath)
	h.Eq(lastOrder.Fee, forwarded)
	h.Eq(int64(0), pending)
	h.Eq(pfBefore+lastOrder.Fee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(h.TotalCharged(h.BarPath), h.TotalForwarded(h.BarPath))
	h.Info(ufmt.Sprintf("Anyone forwarded the last %d BAR of payout fees; every charged fee reached protocol_fee", forwarded))
	println()
}

// Filetests keep the writes made before an abort, so the revert is the last step.
func checkEachOrderAtItsOwnRate(cur realm) {
	println("[SCENARIO] 5. Each order's own fee rate bounds its output check")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 1000)

	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 1)

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 0)

	// The 10% order does not hold the feeless 2-unit order to its rate:
	// the feeless order keeps its one gross unit.
	testing.SetRealm(bob)

	feelessOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2, 1)
	h.Eq(int64(1000), h.ModelGroup(groupID).MaxRate())

	h.SkipToNext(groupID)

	r := h.Quote(groupID)
	h.Eq(int64(1000), r.MaxFeeRate)
	h.Eq(int64(1), h.ParseInt(h.Field(r.JSON, "expectedMinOrderAmountOut")))

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	testing.SetRealm(bob)
	h.Eq(int64(1), h.Claim(0, cur, feelessOrder))

	// A 2-unit order at 10% keeps nothing of its one gross unit, even next
	// to a feeless 1000-unit order.
	testing.SetRealm(carol)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 1)

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 1000)

	testing.SetRealm(bob)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2, 1)

	h.SkipToNext(groupID)

	r = h.Quote(groupID)
	h.Eq(int64(0), h.ParseInt(h.Field(r.JSON, "expectedMinOrderAmountOut")))

	testing.SetRealm(h.KeeperRealm)
	h.Info("ExecuteGroup " + h.Label(groupID) + " by keeper")
	h.Aborts("[GNOSWAP-ORDER-DCA-024] insufficient output per order", func() {
		dca.ExecuteGroup(cross(cur), groupID, r.AmountIn, r.SwapOut, 0)
	})
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 1. Orders keep the rate they were created with
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 2 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-2, deposit 20000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 20000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetExecutionFeeRate 300 bps
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 2 rounds, execution fee 300 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 20000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 40000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 20000, amountOutMin 19974
//     round   : 1, sold 20000 FOO, swap out 19974 BAR, max order fee rate 300 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 19974 BAR before their execution fees, next round at 1234567980
//     escrow  : 20000 FOO, 19974 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 20000, amountOutMin 19942
//     round   : 2, sold 20000 FOO, swap out 19942 BAR, max order fee rate 300 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 19942 BAR before their execution fees, next round at 1234568040
//     escrow  : 0 FOO, 39916 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 19928 BAR to alice, 19928 BAR claimed in total, execution fee 29 BAR at 15 bps, completed
//     escrow  : 0 FOO, 19988 BAR, pending execution fee 0 FOO / 29 BAR
// [INFO] Claim order #2 by bob
//     paid    : 19359 BAR to bob, 19359 BAR claimed in total, execution fee 598 BAR at 300 bps, completed
//     escrow  : 0 FOO, 629 BAR, pending execution fee 0 FOO / 627 BAR
// [INFO] Both orders accrued 19957 BAR: alice paid 29 BAR at 15 bps, bob paid 598 BAR at 300 bps
//
// [SCENARIO] 2. Claiming every round still pays the fee of the whole output
// [INFO] SetExecutionFeeRate 15 bps
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 600 FOO per round, 6 rounds, execution fee 15 bps
//     order   : #3 in FOO>BAR:60:0, rounds 3-8, deposit 3600 FOO, next round at 1234567980
//     logs    : rounds 3-5, 6-8
//     escrow  : 3600 FOO, 629 BAR, pending execution fee 0 FOO / 627 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 600, amountOutMin 597
//     round   : 3, sold 600 FOO, swap out 597 BAR, max order fee rate 15 bps, pending execution fee forwarded 627 BAR
//     orders  : receive 597 BAR before their execution fees, next round at 1234568040
//     escrow  : 3000 FOO, 599 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by carol
//     paid    : 596 BAR to carol, 596 BAR claimed in total, execution fee 0 BAR at 15 bps, active
//     logs    : rounds 3-5, 6-8
//     escrow  : 3000 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 600, amountOutMin 597
//     round   : 4, sold 600 FOO, swap out 597 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 597 BAR before their execution fees, next round at 1234568100
//     escrow  : 2400 FOO, 600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by carol
//     paid    : 595 BAR to carol, 1191 BAR claimed in total, execution fee 1 BAR at 15 bps, active
//     logs    : rounds 3-5, 6-8
//     escrow  : 2400 FOO, 5 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 600, amountOutMin 597
//     round   : 5, sold 600 FOO, swap out 597 BAR, max order fee rate 15 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 597 BAR before their execution fees, next round at 1234568160
//     escrow  : 1800 FOO, 601 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by carol
//     paid    : 595 BAR to carol, 1786 BAR claimed in total, execution fee 2 BAR at 15 bps, active
//     logs    : rounds 6-8
//     escrow  : 1800 FOO, 6 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 600, amountOutMin 597
//     round   : 6, sold 600 FOO, swap out 597 BAR, max order fee rate 15 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 597 BAR before their execution fees, next round at 1234568220
//     escrow  : 1200 FOO, 602 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by carol
//     paid    : 595 BAR to carol, 2381 BAR claimed in total, execution fee 3 BAR at 15 bps, active
//     logs    : rounds 6-8
//     escrow  : 1200 FOO, 7 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 600, amountOutMin 596
//     round   : 7, sold 600 FOO, swap out 596 BAR, max order fee rate 15 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 596 BAR before their execution fees, next round at 1234568280
//     escrow  : 600 FOO, 602 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by carol
//     paid    : 594 BAR to carol, 2975 BAR claimed in total, execution fee 4 BAR at 15 bps, active
//     logs    : rounds 6-8
//     escrow  : 600 FOO, 8 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 600, amountOutMin 596
//     round   : 8, sold 600 FOO, swap out 596 BAR, max order fee rate 15 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 596 BAR before their execution fees, next round at 1234568340
//     escrow  : 0 FOO, 603 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by carol
//     paid    : 594 BAR to carol, 3569 BAR claimed in total, execution fee 5 BAR at 15 bps, completed
//     escrow  : 0 FOO, 9 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] Six claims of 3574 BAR in total: per-claim rounding would charge 0 BAR, the cumulative fee is 5 BAR
//
// [SCENARIO] 3. The quote's maximum fee rate follows the orders still selling
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds, execution fee 1000 bps
//     order   : #4 in FOO>BAR:60:0, rounds 9, deposit 1000 FOO, next round at 1234568280
//     logs    : rounds 9
//     escrow  : 1000 FOO, 9 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 995
//     round   : 9, sold 1000 FOO, swap out 995 BAR, max order fee rate 1000 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 995 BAR before their execution fees, next round at 1234568340
//     escrow  : 0 FOO, 1003 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds, execution fee 0 bps
//     order   : #5 in FOO>BAR:60:0, rounds 10, deposit 1000 FOO, next round at 1234568280
//     logs    : rounds 10
//     escrow  : 1000 FOO, 1003 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2 FOO per round, 1 rounds, execution fee 0 bps
//     order   : #6 in FOO>BAR:60:0, rounds 10, deposit 2 FOO, next round at 1234568280
//     logs    : rounds 10
//     escrow  : 1002 FOO, 1003 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1002, amountOutMin 997
//     round   : 10, sold 1002 FOO, swap out 997 BAR, max order fee rate 0 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 997 BAR before their execution fees, next round at 1234568340
//     escrow  : 0 FOO, 2000 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #4 by alice
//     paid    : 895 BAR to alice, 895 BAR claimed in total, execution fee 99 BAR at 1000 bps, completed
//     escrow  : 0 FOO, 1105 BAR, pending execution fee 0 FOO / 99 BAR
// [INFO] Claim order #5 by carol
//     paid    : 995 BAR to carol, 995 BAR claimed in total, execution fee 0 BAR at 0 bps, completed
//     escrow  : 0 FOO, 110 BAR, pending execution fee 0 FOO / 99 BAR
// [INFO] Claim order #6 by bob
//     paid    : 1 BAR to bob, 1 BAR claimed in total, execution fee 0 BAR at 0 bps, completed
//     escrow  : 0 FOO, 109 BAR, pending execution fee 0 FOO / 99 BAR
// [INFO] The 1000 bps order paid 99 BAR of fee; after it stopped selling the maximum rate fell to 0 bps and the feeless 2-unit order was paid 1 BAR
//
// [SCENARIO] 4. Payout fees after the last round wait for CollectPendingExecutionFee
// [INFO] SetExecutionFeeRate 200 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 1 rounds, execution fee 200 bps
//     order   : #7 in FOO>BAR:60:0, rounds 11, deposit 10000 FOO, next round at 1234568280
//     logs    : rounds 11
//     escrow  : 10000 FOO, 109 BAR, pending execution fee 0 FOO / 99 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 10000, amountOutMin 9955
//     round   : 11, sold 10000 FOO, swap out 9955 BAR, max order fee rate 200 bps, pending execution fee forwarded 99 BAR
//     orders  : receive 9955 BAR before their execution fees, next round at 1234568340
//     escrow  : 0 FOO, 9965 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #7 by alice
//     paid    : 9755 BAR to alice, 9755 BAR claimed in total, execution fee 199 BAR at 200 bps, completed
//     escrow  : 0 FOO, 210 BAR, pending execution fee 0 FOO / 199 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] CollectPendingExecutionFee BAR by carol
//     fee     : forwarded 0 BAR, pending 199 BAR
//     escrow  : 0 FOO, 210 BAR, pending execution fee 0 FOO / 199 BAR
// [INFO] GnoSwap protocol fee halt false
// [INFO] CollectPendingExecutionFee BAR by carol
//     fee     : forwarded 199 BAR, pending 0 BAR
//     escrow  : 0 FOO, 11 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Anyone forwarded the last 199 BAR of payout fees; every charged fee reached protocol_fee
//
// [SCENARIO] 5. Each order's own fee rate bounds its output check
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds, execution fee 1000 bps
//     order   : #8 in FOO>BAR:60:0, rounds 12, deposit 1000 FOO, next round at 1234568280
//     logs    : rounds 12
//     escrow  : 1000 FOO, 11 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2 FOO per round, 1 rounds, execution fee 0 bps
//     order   : #9 in FOO>BAR:60:0, rounds 12, deposit 2 FOO, next round at 1234568280
//     logs    : rounds 12
//     escrow  : 1002 FOO, 11 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1002, amountOutMin 996
//     round   : 12, sold 1002 FOO, swap out 996 BAR, max order fee rate 1000 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 996 BAR before their execution fees, next round at 1234568340
//     escrow  : 0 FOO, 1007 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #9 by bob
//     paid    : 1 BAR to bob, 1 BAR claimed in total, execution fee 0 BAR at 0 bps, completed
//     escrow  : 0 FOO, 1006 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds, execution fee 0 bps
//     order   : #10 in FOO>BAR:60:0, rounds 13, deposit 1000 FOO, next round at 1234568280
//     logs    : rounds 13
//     escrow  : 1000 FOO, 1006 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2 FOO per round, 1 rounds, execution fee 1000 bps
//     order   : #11 in FOO>BAR:60:0, rounds 13, deposit 2 FOO, next round at 1234568280
//     logs    : rounds 13
//     escrow  : 1002 FOO, 1006 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-024] insufficient output per order"
//
// [SCENARIO] done
