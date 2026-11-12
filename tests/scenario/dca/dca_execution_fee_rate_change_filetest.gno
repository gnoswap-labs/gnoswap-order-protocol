// PKGPATH: gno.land/r/demo/main

// DCA order - SetExecutionFeeRate between rounds. CreateOrder snapshots the
// rate in effect; a later change (0, 1%, 2.5%, the 10% maximum, 0) never
// alters an existing order's rate, its claimable output, or its fees. A
// round charges no fee and credits the whole swap output; each payout
// charges the order's own rate on its lifetime gross output and holds the
// fee pending until the next round of the output token forwards it to
// protocol_fee. Orders created after a change use the new rate, so orders
// at 15 bps, 2.5% and 10% in one group pay different fees on equal gross
// output, and the highest rate of the selling orders bounds the quote. While GnoSwap
// protocol fee collection is halted claims keep working and rounds keep the
// fees pending; the first round after the resume forwards all of them.
// The keeper earns nothing.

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

	alice, bob, carol, dave                     runtime.Realm
	aliceOrder, bobOrder, carolOrder, daveOrder *h.Order

	pfStart     int64
	haltPending int64
	halted      bool // GnoSwap protocol fee collection halt
)

func main(cur realm) {
	setup(cur)
	rejectInvalidRatesAndCallers(cur)
	keepTheSnapshottedRate(cur)
	chargeEachOrderItsOwnRate(cur)
	holdFeesWhileProtocolFeeHalted(cur)
	forwardPendingFeesAfterTheHalt(cur)
	claimNetOutput(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob, carol, dave = h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave")
	pfStart = h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 8)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3_000, 8)

	println()
}

func rejectInvalidRatesAndCallers(cur realm) {
	println("[SCENARIO] 1. Invalid rates and non-admin callers are rejected")
	testing.SetRealm(h.AdminRealm)
	h.Info("SetExecutionFeeRate 1001 bps by admin (above the 1000 bps maximum)")
	h.Aborts("[GNOSWAP-ORDER-DCA-018] invalid execution fee rate", func() { dca.SetExecutionFeeRate(cross(cur), 1001) })
	h.Info("SetExecutionFeeRate -1 bps by admin")
	h.Aborts("[GNOSWAP-ORDER-DCA-018]", func() { dca.SetExecutionFeeRate(cross(cur), -1) })
	testing.SetRealm(alice)
	h.Info("SetExecutionFeeRate 100 bps by alice (not admin)")
	h.Aborts("unauthorized", func() { dca.SetExecutionFeeRate(cross(cur), 100) })
	h.Eq(int64(15), h.Config().ExecutionFeeRate())
	h.Info(ufmt.Sprintf("Execution fee rate stays %d bps", h.Config().ExecutionFeeRate()))
	println()
}

func keepTheSnapshottedRate(cur realm) {
	println("[SCENARIO] 2. Rate changes between rounds leave the existing orders at 15 bps")

	for _, rate := range []int64{0, 100, 250, 1000, 0} {
		aliceClaimable := dca.GetClaimableAmount(aliceOrder.ID)
		bobClaimable := dca.GetClaimableAmount(bobOrder.ID)

		testing.SetRealm(h.AdminRealm)
		h.SetExecutionFeeRate(0, cur, rate)

		// Neither the orders' rate, their earned output, nor the group's
		// bound move.
		h.Eq(int64(15), h.MustOrder(dca.GetOrder(aliceOrder.ID)).ExecutionFeeRate())
		h.Eq(int64(15), h.MustOrder(dca.GetOrder(bobOrder.ID)).ExecutionFeeRate())
		h.Eq(int64(15), h.QuotedMaxRate(groupID))
		h.Eq(aliceClaimable, dca.GetClaimableAmount(aliceOrder.ID))
		h.Eq(bobClaimable, dca.GetClaimableAmount(bobOrder.ID))

		h.SkipToNext(groupID)

		r := round(cur)
		h.Eq(int64(15), r.MaxFeeRate)

		// Alice claims every round at 15 bps; bob lets his output accrue.
		testing.SetRealm(alice)
		claim(cur, aliceOrder)
	}

	println()
}

func chargeEachOrderItsOwnRate(cur realm) {
	println("[SCENARIO] 3. Orders created after a change use the new rate: 15 bps, 2.5% and 10% on equal output")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 250)

	testing.SetRealm(carol)

	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 3)
	h.Eq(int64(250), h.MustOrder(dca.GetOrder(carolOrder.ID)).ExecutionFeeRate())
	h.Eq(int64(250), h.QuotedMaxRate(groupID))

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 1000)

	testing.SetRealm(dave)

	daveOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 3)
	h.Eq(int64(1000), h.MustOrder(dca.GetOrder(daveOrder.ID)).ExecutionFeeRate())
	h.Eq(int64(1000), h.QuotedMaxRate(groupID))
	// Carol keeps 2.5% though the config moved on.
	h.Eq(int64(250), h.MustOrder(dca.GetOrder(carolOrder.ID)).ExecutionFeeRate())

	h.SkipToNext(groupID)

	r := round(cur)
	// The quote bounds the fees by the highest selling rate, 10%.
	h.Eq(int64(1000), r.MaxFeeRate)
	h.Eq(r.SwapOut-r.SwapOut*9/10, r.ExecutionFee)

	// Alice, carol and dave sold 10000 FOO each since their last payout.
	// Alice's earlier claims may carry a remainder below one unit, which can
	// add one unit to hers; carol and dave are paid for the first time.
	gross := carolOrder.OwedGross()
	h.Eq(gross, daveOrder.OwedGross())

	carried := aliceOrder.OwedGross() - gross
	h.Ok(carried >= 0 && carried <= 1, "equal gross output up to a carried unit")

	testing.SetRealm(alice)

	aliceFee := claim(cur, aliceOrder)

	testing.SetRealm(carol)

	carolFee := claim(cur, carolOrder)

	testing.SetRealm(dave)

	daveFee := claim(cur, daveOrder)

	h.Eq(gross*250/h.BPS, carolFee)
	h.Eq(gross*1000/h.BPS, daveFee)
	h.Ok(aliceFee < carolFee && carolFee < daveFee, "each order pays its own rate")
	h.Info(ufmt.Sprintf("On %d BAR gross each: alice pays %d BAR at 15 bps, carol %d BAR at 250 bps, dave %d BAR at 1000 bps",
		gross, aliceFee, carolFee, daveFee))
	h.Info(ufmt.Sprintf("Pending execution fee: %d BAR", dca.GetPendingExecutionFeeAmount(h.BarPath)))
	println()
}

func holdFeesWhileProtocolFeeHalted(cur realm) {
	println("[SCENARIO] 4. GnoSwap protocol fee halt: the round and later claims keep the fees pending")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 500) // affects no existing order
	h.SetProtocolFeeHalted(0, cur, true)
	halted = true

	h.SkipToNext(groupID)

	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)
	h.Ok(pending > 0, "the claims of round 6 left fees pending")
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	round(cur)
	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(pending, dca.GetPendingExecutionFeeAmount(h.BarPath))

	// Claims keep working; their fees add to the pending amount.
	fees := int64(0)

	testing.SetRealm(carol)

	fees += claim(cur, carolOrder)

	testing.SetRealm(dave)

	fees += claim(cur, daveOrder)
	haltPending = pending + fees
	h.Eq(haltPending, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Info(ufmt.Sprintf("Pending after the halted round and claims: %d BAR", haltPending))
	println()
}

func forwardPendingFeesAfterTheHalt(cur realm) {
	println("[SCENARIO] 5. The first round after the resume forwards every pending fee")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, false)
	halted = false

	h.SkipToNext(groupID)

	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	round(cur)

	forwarded := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) - pfBefore
	h.Eq(haltPending, forwarded)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Info(ufmt.Sprintf("protocol_fee received %d BAR: every fee held during the halt", forwarded))
	println()
}

func claimNetOutput(cur realm) {
	println("[SCENARIO] 6. Claims pay the net output of every round at each order's own rate")

	g := h.ModelGroup(groupID)
	h.Eq(uint64(8), g.Round)

	for _, o := range []*h.Order{aliceOrder, bobOrder, carolOrder, daveOrder} {
		testing.SetRealm(h.User(h.Name(o.Owner)))
		claim(cur, o)
		h.Ok(!o.Active, "the order completed")
	}

	testing.SetRealm(bob)
	h.CollectPending(0, cur, h.BarPath)

	total := int64(0)

	for _, o := range []*h.Order{aliceOrder, bobOrder, carolOrder, daveOrder} {
		h.Eq((o.Paid+o.Fee)*o.Rate/h.BPS, o.Fee)
		total += o.Fee
	}

	h.Eq(total, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfStart)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Eq(int64(0), h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	h.Info(ufmt.Sprintf("Paid: alice %d BAR (fee %d), bob %d BAR (fee %d), carol %d BAR (fee %d), dave %d BAR (fee %d)",
		aliceOrder.Paid, aliceOrder.Fee, bobOrder.Paid, bobOrder.Fee, carolOrder.Paid, carolOrder.Fee, daveOrder.Paid, daveOrder.Fee))
	h.Info(ufmt.Sprintf("protocol_fee received %d BAR in total, %d BAR dust stays in escrow", total, h.Escrow(h.BarPath)))
	println()
}

// round runs the group's next round as the keeper and checks that it
// credits the whole swap output and forwards the pending fee to
// protocol_fee, unless GnoSwap protocol fee collection is halted.
func round(cur realm) h.RoundQuote {
	r := h.Quote(groupID)
	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	escrow := h.Escrow(h.BarPath)

	testing.SetRealm(h.KeeperRealm)

	_, out := h.Execute(0, cur, groupID)
	h.Eq(r.SwapOut, out)
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))

	forwarded := pending
	if halted {
		forwarded = 0
	}

	h.Eq(pfBefore+forwarded, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(escrow+out-forwarded, h.Escrow(h.BarPath))
	h.Info(ufmt.Sprintf("Round %d: swap out %d BAR all credited, max order rate %d bps, forwarded %d BAR pending",
		h.ModelGroup(groupID).Round, r.SwapOut, r.MaxFeeRate, forwarded))

	return r
}

// claim claims an order as the current caller and checks its execution fee
// against floor((paidGross + gross) * rate / 10000) - floor(paidGross * rate
// / 10000) at the order's own rate; the fee stays pending and protocol_fee
// does not move. It returns the fee.
func claim(cur realm, o *h.Order) int64 {
	paidGross := o.Paid + o.Fee
	gross := o.OwedGross()
	fee := (paidGross+gross)*o.Rate/h.BPS - paidGross*o.Rate/h.BPS
	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)
	pf := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	got := h.Claim(0, cur, o)

	h.Eq(gross-fee, got)
	h.Eq(pending+fee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(pf, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))

	return fee
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 8 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-8, deposit 80000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7-8
//     escrow  : 80000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 8 rounds, execution fee 15 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-8, deposit 24000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7-8
//     escrow  : 104000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. Invalid rates and non-admin callers are rejected
// [INFO] SetExecutionFeeRate 1001 bps by admin (above the 1000 bps maximum)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-018] invalid execution fee rate"
// [INFO] SetExecutionFeeRate -1 bps by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-018]"
// [INFO] SetExecutionFeeRate 100 bps by alice (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] Execution fee rate stays 15 bps
//
// [SCENARIO] 2. Rate changes between rounds leave the existing orders at 15 bps
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12986
//     round   : 1, sold 13000 FOO, swap out 12986 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 12986 BAR before their execution fees, next round at 1234567980
//     escrow  : 91000 FOO, 12986 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1: swap out 12986 BAR all credited, max order rate 15 bps, forwarded 0 BAR pending
// [INFO] Claim order #1 by alice
//     paid    : 9975 BAR to alice, 9975 BAR claimed in total, execution fee 14 BAR at 15 bps, active
//     logs    : rounds 1-3, 4-6, 7-8
//     escrow  : 91000 FOO, 3011 BAR, pending execution fee 0 FOO / 14 BAR
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12973
//     round   : 2, sold 13000 FOO, swap out 12973 BAR, max order fee rate 15 bps, pending execution fee forwarded 14 BAR
//     orders  : receive 12973 BAR before their execution fees, next round at 1234568040
//     escrow  : 78000 FOO, 15970 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2: swap out 12973 BAR all credited, max order rate 15 bps, forwarded 14 BAR pending
// [INFO] Claim order #1 by alice
//     paid    : 9964 BAR to alice, 19939 BAR claimed in total, execution fee 29 BAR at 15 bps, active
//     logs    : rounds 1-3, 4-6, 7-8
//     escrow  : 78000 FOO, 6006 BAR, pending execution fee 0 FOO / 15 BAR
// [INFO] SetExecutionFeeRate 250 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12959
//     round   : 3, sold 13000 FOO, swap out 12959 BAR, max order fee rate 15 bps, pending execution fee forwarded 15 BAR
//     orders  : receive 12959 BAR before their execution fees, next round at 1234568100
//     escrow  : 65000 FOO, 18950 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3: swap out 12959 BAR all credited, max order rate 15 bps, forwarded 15 BAR pending
// [INFO] Claim order #1 by alice
//     paid    : 9953 BAR to alice, 29892 BAR claimed in total, execution fee 44 BAR at 15 bps, active
//     logs    : rounds 4-6, 7-8
//     escrow  : 65000 FOO, 8997 BAR, pending execution fee 0 FOO / 15 BAR
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12946
//     round   : 4, sold 13000 FOO, swap out 12946 BAR, max order fee rate 15 bps, pending execution fee forwarded 15 BAR
//     orders  : receive 12946 BAR before their execution fees, next round at 1234568160
//     escrow  : 52000 FOO, 21928 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4: swap out 12946 BAR all credited, max order rate 15 bps, forwarded 15 BAR pending
// [INFO] Claim order #1 by alice
//     paid    : 9944 BAR to alice, 39836 BAR claimed in total, execution fee 59 BAR at 15 bps, active
//     logs    : rounds 4-6, 7-8
//     escrow  : 52000 FOO, 11984 BAR, pending execution fee 0 FOO / 15 BAR
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12933
//     round   : 5, sold 13000 FOO, swap out 12933 BAR, max order fee rate 15 bps, pending execution fee forwarded 15 BAR
//     orders  : receive 12933 BAR before their execution fees, next round at 1234568220
//     escrow  : 39000 FOO, 24902 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5: swap out 12933 BAR all credited, max order rate 15 bps, forwarded 15 BAR pending
// [INFO] Claim order #1 by alice
//     paid    : 9933 BAR to alice, 49769 BAR claimed in total, execution fee 74 BAR at 15 bps, active
//     logs    : rounds 4-6, 7-8
//     escrow  : 39000 FOO, 14969 BAR, pending execution fee 0 FOO / 15 BAR
//
// [SCENARIO] 3. Orders created after a change use the new rate: 15 bps, 2.5% and 10% on equal output
// [INFO] SetExecutionFeeRate 250 bps
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 3 rounds, execution fee 250 bps
//     order   : #3 in FOO>BAR:60:0, rounds 6-8, deposit 30000 FOO, next round at 1234568220
//     logs    : rounds 6-8
//     escrow  : 69000 FOO, 14969 BAR, pending execution fee 0 FOO / 15 BAR
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 3 rounds, execution fee 1000 bps
//     order   : #4 in FOO>BAR:60:0, rounds 6-8, deposit 30000 FOO, next round at 1234568220
//     logs    : rounds 6-8
//     escrow  : 99000 FOO, 14969 BAR, pending execution fee 0 FOO / 15 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 33000, amountOutMin 32772
//     round   : 6, sold 33000 FOO, swap out 32772 BAR, max order fee rate 1000 bps, pending execution fee forwarded 15 BAR
//     orders  : receive 32772 BAR before their execution fees, next round at 1234568280
//     escrow  : 66000 FOO, 47726 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6: swap out 32772 BAR all credited, max order rate 1000 bps, forwarded 15 BAR pending
// [INFO] Claim order #1 by alice
//     paid    : 9916 BAR to alice, 59685 BAR claimed in total, execution fee 89 BAR at 15 bps, active
//     logs    : rounds 7-8
//     escrow  : 66000 FOO, 37810 BAR, pending execution fee 0 FOO / 15 BAR
// [INFO] Claim order #3 by carol
//     paid    : 9682 BAR to carol, 9682 BAR claimed in total, execution fee 248 BAR at 250 bps, active
//     logs    : rounds 6-8
//     escrow  : 66000 FOO, 28128 BAR, pending execution fee 0 FOO / 263 BAR
// [INFO] Claim order #4 by dave
//     paid    : 8937 BAR to dave, 8937 BAR claimed in total, execution fee 993 BAR at 1000 bps, active
//     logs    : rounds 6-8
//     escrow  : 66000 FOO, 19191 BAR, pending execution fee 0 FOO / 1256 BAR
// [INFO] On 9930 BAR gross each: alice pays 15 BAR at 15 bps, carol 248 BAR at 250 bps, dave 993 BAR at 1000 bps
// [INFO] Pending execution fee: 1256 BAR
//
// [SCENARIO] 4. GnoSwap protocol fee halt: the round and later claims keep the fees pending
// [INFO] SetExecutionFeeRate 500 bps
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 33000, amountOutMin 32687
//     round   : 7, sold 33000 FOO, swap out 32687 BAR, max order fee rate 1000 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 32687 BAR before their execution fees, next round at 1234568340
//     escrow  : 33000 FOO, 51878 BAR, pending execution fee 0 FOO / 1256 BAR
// [INFO] Round 7: swap out 32687 BAR all credited, max order rate 1000 bps, forwarded 0 BAR pending
// [INFO] Claim order #3 by carol
//     paid    : 9659 BAR to carol, 19341 BAR claimed in total, execution fee 495 BAR at 250 bps, active
//     logs    : rounds 6-8
//     escrow  : 33000 FOO, 42219 BAR, pending execution fee 0 FOO / 1503 BAR
// [INFO] Claim order #4 by dave
//     paid    : 8916 BAR to dave, 17853 BAR claimed in total, execution fee 1983 BAR at 1000 bps, active
//     logs    : rounds 6-8
//     escrow  : 33000 FOO, 33303 BAR, pending execution fee 0 FOO / 2493 BAR
// [INFO] Pending after the halted round and claims: 2493 BAR
//
// [SCENARIO] 5. The first round after the resume forwards every pending fee
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 33000, amountOutMin 32603
//     round   : 8, sold 33000 FOO, swap out 32603 BAR, max order fee rate 1000 bps, pending execution fee forwarded 2493 BAR
//     orders  : receive 32603 BAR before their execution fees, next round at 1234568400
//     escrow  : 0 FOO, 63413 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 8: swap out 32603 BAR all credited, max order rate 1000 bps, forwarded 2493 BAR pending
// [INFO] protocol_fee received 2493 BAR: every fee held during the halt
//
// [SCENARIO] 6. Claims pay the net output of every round at each order's own rate
// [INFO] Claim order #1 by alice
//     paid    : 19755 BAR to alice, 79440 BAR claimed in total, execution fee 119 BAR at 15 bps, completed
//     escrow  : 0 FOO, 43658 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Claim order #2 by bob
//     paid    : 23832 BAR to bob, 23832 BAR claimed in total, execution fee 35 BAR at 15 bps, completed
//     escrow  : 0 FOO, 19826 BAR, pending execution fee 0 FOO / 65 BAR
// [INFO] Claim order #3 by carol
//     paid    : 9632 BAR to carol, 28973 BAR claimed in total, execution fee 742 BAR at 250 bps, completed
//     escrow  : 0 FOO, 10194 BAR, pending execution fee 0 FOO / 312 BAR
// [INFO] Claim order #4 by dave
//     paid    : 8891 BAR to dave, 26744 BAR claimed in total, execution fee 2971 BAR at 1000 bps, completed
//     escrow  : 0 FOO, 1303 BAR, pending execution fee 0 FOO / 1300 BAR
// [INFO] CollectPendingExecutionFee BAR by bob
//     fee     : forwarded 1300 BAR, pending 0 BAR
//     escrow  : 0 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Paid: alice 79440 BAR (fee 119), bob 23832 BAR (fee 35), carol 28973 BAR (fee 742), dave 26744 BAR (fee 2971)
// [INFO] protocol_fee received 3867 BAR in total, 3 BAR dust stays in escrow
//
// [SCENARIO] done
