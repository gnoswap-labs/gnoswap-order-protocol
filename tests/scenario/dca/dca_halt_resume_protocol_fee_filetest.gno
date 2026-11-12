// PKGPATH: gno.land/r/demo/main

// DCA order - protocol fee collection after a halt is lifted, at the
// default 15 bps execution fee.
//
// Rounds charge no fee and credit the whole swap output (the pool swap
// charges no router fee). Each payout charges the order's 15 bps on its
// gross output and holds the fee pending; the next round of the output
// token forwards it to protocol_fee. A GnoSwap protocol fee halt lets
// rounds and claims run but keeps every fee pending, and
// CollectPendingExecutionFee leaves it pending too; the first round after
// the resume forwards all of it once. A DCA execute halt
// (gno.land/r/gnoswap/order/halt) stops rounds, so no fee moves; after the
// resume the stalled round runs once and forwards exactly what was pending.
//
// A fee held through a group's final round and its last claims stays
// pending while the group is idle: lifting the halt alone does not forward
// it. The next round of another group with the same output token forwards
// it once, and that group's orders are not charged for it: they pay only
// their own fee, which CollectPendingExecutionFee forwards at the end.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/halt"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const (
	ape  int64 = 100_000
	rate int64 = 15
)

var (
	minuteGroup = h.FooBar(h.Minute)
	hourGroup   = h.FooBar(h.Hour)

	alice runtime.Realm
	bob   runtime.Realm
	carol runtime.Realm

	aliceOrder *h.Order
	bobOrder   *h.Order
	carolOrder *h.Order

	pfStart int64
	// Execution fee held during the protocol fee halt of round 2.
	haltedFee int64
	// Execution fee held through the minute group's final round.
	finalFee int64
	// BAR the minute group's orders were credited but never paid or charged.
	minuteDust int64
)

func main(cur realm) {
	setup(cur)
	collectFeesBeforeTheHalt(cur)
	holdFeesDuringTheProtocolFeeHalt(cur)
	forwardHeldFeesAfterTheResume(cur)
	stopRoundsDuringTheExecuteHalt(cur)
	runTheStalledRoundAfterTheResume(cur)
	holdTheFinalRoundFees(cur)
	settleEveryOrderWhileTheFeeIsPending(cur)
	keepTheFeePendingAfterTheResume(cur)
	forwardThePendingFeeThroughAnotherGroup(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.Eq(rate, h.Config().ExecutionFeeRate())
	h.Info("Default execution fee rate: 15 bps")
	pfStart = h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	alice = h.User("alice")
	bob = h.User("bob")
	carol = h.User("carol")

	println()
}

func collectFeesBeforeTheHalt(cur realm) {
	println("[SCENARIO] 1. Alice's 4-round order: round 1 credits the whole output, her claim holds her fee pending")
	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, ape, 4)

	h.SkipToNext(minuteGroup)
	round(cur, minuteGroup, 0)

	testing.SetRealm(alice)

	fee := claim(cur, aliceOrder)
	h.Ok(fee > 0, "alice's claim charges 15 bps")
	h.Eq(fee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(pfStart, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	println()
}

func holdFeesDuringTheProtocolFeeHalt(cur realm) {
	println("[SCENARIO] 2. GnoSwap protocol fee halt: round 2 and alice's claim run, every fee stays pending")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(minuteGroup)

	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)

	round(cur, minuteGroup, 0) // keeps the round-1 claim's fee pending

	testing.SetRealm(alice)

	haltedFee = pending + claim(cur, aliceOrder)
	h.Eq(haltedFee, dca.GetPendingExecutionFeeAmount(h.BarPath))

	// The collector cannot forward it either.
	testing.SetRealm(carol)

	forwarded, left := h.CollectPending(0, cur, h.BarPath)
	h.Eq(int64(0), forwarded)
	h.Eq(haltedFee, left)

	h.Eq(pfStart, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Info("protocol_fee received nothing")
	h.Detail("pending", "execution fee "+amount(haltedFee))
	println()
}

func forwardHeldFeesAfterTheResume(cur realm) {
	println("[SCENARIO] 3. Resume: round 3 forwards the held fees once")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, false)
	h.SkipToNext(minuteGroup)

	round(cur, minuteGroup, haltedFee)
	h.Eq(pfStart+haltedFee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Info(ufmt.Sprintf("protocol_fee received %s, every fee held during the halt", amount(haltedFee)))

	// The halt only delayed the fees: alice's payouts are every round's
	// output less 15 bps of it.
	testing.SetRealm(alice)
	claim(cur, aliceOrder)

	g := h.ModelGroup(minuteGroup)
	gross := aliceOrder.Paid + aliceOrder.Fee
	h.Ok(gross <= g.TotalOut && g.TotalOut-gross <= int64(g.Round), "alice's gross output is rounds 1-3's output less dust")
	h.Eq(gross*rate/h.BPS, aliceOrder.Fee)
	h.Info(ufmt.Sprintf("Alice was paid %s and charged %s of the %s credited in rounds 1-3",
		amount(aliceOrder.Paid), amount(aliceOrder.Fee), amount(g.TotalOut)))
	println()
}

func stopRoundsDuringTheExecuteHalt(cur realm) {
	println("[SCENARIO] 4. DCA execute halt: round 4 cannot run and no fee moves")
	testing.SetRealm(h.AdminRealm)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, true)
	h.Info("SetHalted dca/execute true by admin")
	h.Detail("halted", halt.GetHaltedJSON(halt.TargetDCA))

	h.SkipToNext(minuteGroup)
	h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))
	h.Info("GetExecutableGroups: none")

	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	escrowFoo, escrowBar := h.Escrow(h.FooPath), h.Escrow(h.BarPath)
	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)
	h.Ok(pending > 0, "alice's round-3 claim left a fee pending")
	round := h.MustGroup(dca.GetGroup(minuteGroup)).Round()

	testing.SetRealm(h.KeeperRealm)
	h.Info("ExecuteGroup " + h.Label(minuteGroup) + " by keeper")
	h.Aborts("[GNOSWAP-ORDER-DCA-021]", func() { dca.ExecuteGroup(cross(cur), minuteGroup, 0, 0, 0) })

	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(escrowFoo, h.Escrow(h.FooPath))
	h.Eq(escrowBar, h.Escrow(h.BarPath))
	h.Eq(round, h.MustGroup(dca.GetGroup(minuteGroup)).Round())
	h.Eq(pending, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.CheckAll()
	h.Info(ufmt.Sprintf("Round stays %d; protocol_fee, escrow and the %s pending fee unchanged", round, amount(pending)))
	println()
}

func runTheStalledRoundAfterTheResume(cur realm) {
	println("[SCENARIO] 5. Resume: the stalled round 4 runs once and forwards exactly the pending fee")
	testing.SetRealm(h.AdminRealm)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, false)
	h.Info("SetHalted dca/execute false by admin")
	h.Detail("halted", halt.GetHaltedJSON(halt.TargetDCA))
	h.Eq(minuteGroup, h.DueIDs(dca.GetExecutableGroups("", 10)))

	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	round(cur, minuteGroup, pending)

	testing.SetRealm(h.KeeperRealm)
	h.Info("ExecuteGroup " + h.Label(minuteGroup) + " by keeper (same round again)")
	h.Aborts("[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), minuteGroup, 0, 0, 0) })
	h.Eq(pfBefore+pending, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))

	// Round 4 was alice's last: her final claim completes the order.
	testing.SetRealm(alice)
	claim(cur, aliceOrder)
	h.Ok(!h.OrderExists(aliceOrder.ID), "alice's order completed")
	h.Eq((aliceOrder.Paid+aliceOrder.Fee)*rate/h.BPS, aliceOrder.Fee)
	println()
}

func holdTheFinalRoundFees(cur realm) {
	println("[SCENARIO] 6. Bob's 2-round order: the protocol fee halt covers its final round")
	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, ape, 2)

	h.SkipToNext(minuteGroup)
	round(cur, minuteGroup, dca.GetPendingExecutionFeeAmount(h.BarPath)) // forwards alice's last fee

	testing.SetRealm(bob)

	bobFee := claim(cur, bobOrder)

	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(minuteGroup)

	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	round(cur, minuteGroup, 0)

	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(bobFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(int64(0), h.ModelGroup(minuteGroup).OrderAmount())
	h.Info("The minute group is idle after its final round")
	h.Detail("pending", "execution fee "+amount(bobFee))
	println()
}

func settleEveryOrderWhileTheFeeIsPending(cur realm) {
	println("[SCENARIO] 7. Bob's claim during the halt deletes the last order; the fees stay pending")

	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)

	testing.SetRealm(bob)

	finalFee = pending + claim(cur, bobOrder)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob's order completed")
	h.Eq(finalFee, dca.GetPendingExecutionFeeAmount(h.BarPath))

	g := h.ModelGroup(minuteGroup)
	h.Eq(int64(0), g.ActiveCount())

	// Every order is settled: the BAR escrow is the pending fee and the
	// rounding dust the orders were credited but not paid or charged.
	minuteDust = g.TotalOut - h.TotalPaid(h.BarPath) - h.TotalCharged(h.BarPath)
	h.Ok(minuteDust >= 0 && minuteDust <= int64(g.Round), "dust is at most a unit per round")
	h.Eq(finalFee+minuteDust, h.Escrow(h.BarPath))
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Info(ufmt.Sprintf("BAR escrow %s = pending execution fee %s + dust %s",
		amount(h.Escrow(h.BarPath)), amount(finalFee), amount(minuteDust)))
	println()
}

func keepTheFeePendingAfterTheResume(cur realm) {
	println("[SCENARIO] 8. Resume with no round scheduled: the fee is not forwarded")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, false)

	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	testing.SkipHeights(h.Minute / 5)

	h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))
	h.Info("GetExecutableGroups: none")

	testing.SetRealm(h.KeeperRealm)
	h.Info("ExecuteGroup " + h.Label(minuteGroup) + " by keeper (idle group)")
	h.Aborts("[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), minuteGroup, 0, 0, 0) })

	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(finalFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(finalFee+minuteDust, h.Escrow(h.BarPath))
	h.CheckAll()
	h.Info("Pending execution fee is still " + amount(finalFee) + "; protocol_fee unchanged")
	println()
}

func forwardThePendingFeeThroughAnotherGroup(cur realm) {
	println("[SCENARIO] 9. Carol's hourly FOO>BAR round forwards the old fee once and is not charged for it")
	testing.SetRealm(carol)

	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Hour, 0, ape, 1)

	h.SkipToNext(hourGroup)

	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	r := round(cur, hourGroup, finalFee)

	h.Eq(pfBefore+finalFee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Info(ufmt.Sprintf("protocol_fee received the held %s; carol's orders were credited the whole %s",
		amount(finalFee), amount(r.SwapOut)))

	// Carol pays only her own 15 bps on her round's output.
	testing.SetRealm(carol)

	gross := carolOrder.OwedGross()
	fee := claim(cur, carolOrder)
	h.Eq(gross*rate/h.BPS, fee)
	h.Ok(gross <= r.SwapOut && r.SwapOut-gross <= 1, "carol accrued her round's output less dust")
	h.Ok(!h.OrderExists(carolOrder.ID), "carol's order completed")

	forwarded, left := h.CollectPending(0, cur, h.BarPath)
	h.Eq(fee, forwarded)
	h.Eq(int64(0), left)

	// Forwarded once: protocol_fee holds exactly every order's fee.
	h.Eq(aliceOrder.Fee+bobOrder.Fee+carolOrder.Fee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfStart)
	h.Eq(minuteDust+r.SwapOut-gross, h.Escrow(h.BarPath))
	h.Info(ufmt.Sprintf("BAR escrow %s is only the two groups' dust", amount(h.Escrow(h.BarPath))))
	println()
}

// round runs a group's round as the keeper and checks that it credits the
// whole swap output and forwards exactly wantForwarded to protocol_fee.
func round(cur realm, gid string, wantForwarded int64) h.RoundQuote {
	r := h.Quote(gid)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	escrow := h.Escrow(h.BarPath)

	testing.SetRealm(h.KeeperRealm)

	_, out := h.Execute(0, cur, gid)

	h.Eq(r.SwapOut, out)
	h.Eq(pfBefore+wantForwarded, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(escrow+out-wantForwarded, h.Escrow(h.BarPath))

	return r
}

// claim claims an order as the current caller and checks its execution fee
// against floor((paidGross + gross) * 15 / 10000) - floor(paidGross * 15 /
// 10000); the fee stays pending and protocol_fee does not move. It returns
// the fee.
func claim(cur realm, o *h.Order) int64 {
	h.Eq(rate, o.Rate)
	paidGross := o.Paid + o.Fee
	gross := o.OwedGross()
	fee := (paidGross+gross)*rate/h.BPS - paidGross*rate/h.BPS
	pending := dca.GetPendingExecutionFeeAmount(h.BarPath)
	pf := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	got := h.Claim(0, cur, o)

	h.Eq(gross-fee, got)
	h.Eq(pending+fee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(pf, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))

	return fee
}

func amount(v int64) string { return h.Amount(v, h.BarPath) }

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] Default execution fee rate: 15 bps
//
// [SCENARIO] 1. Alice's 4-round order: round 1 credits the whole output, her claim holds her fee pending
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 4 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 400000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 400000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 99558
//     round   : 1, sold 100000 FOO, swap out 99558 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 99558 BAR before their execution fees, next round at 1234567980
//     escrow  : 300000 FOO, 99558 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 99408 BAR to alice, 99408 BAR claimed in total, execution fee 149 BAR at 15 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 300000 FOO, 150 BAR, pending execution fee 0 FOO / 149 BAR
//
// [SCENARIO] 2. GnoSwap protocol fee halt: round 2 and alice's claim run, every fee stays pending
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 98781
//     round   : 2, sold 100000 FOO, swap out 98781 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 98781 BAR before their execution fees, next round at 1234568040
//     escrow  : 200000 FOO, 98931 BAR, pending execution fee 0 FOO / 149 BAR
// [INFO] Claim order #1 by alice
//     paid    : 98633 BAR to alice, 198041 BAR claimed in total, execution fee 297 BAR at 15 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 200000 FOO, 298 BAR, pending execution fee 0 FOO / 297 BAR
// [INFO] CollectPendingExecutionFee BAR by carol
//     fee     : forwarded 0 BAR, pending 297 BAR
//     escrow  : 200000 FOO, 298 BAR, pending execution fee 0 FOO / 297 BAR
// [INFO] protocol_fee received nothing
//     pending : execution fee 297 BAR
//
// [SCENARIO] 3. Resume: round 3 forwards the held fees once
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 98013
//     round   : 3, sold 100000 FOO, swap out 98013 BAR, max order fee rate 15 bps, pending execution fee forwarded 297 BAR
//     orders  : receive 98013 BAR before their execution fees, next round at 1234568100
//     escrow  : 100000 FOO, 98014 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 297 BAR, every fee held during the halt
// [INFO] Claim order #1 by alice
//     paid    : 97866 BAR to alice, 295907 BAR claimed in total, execution fee 444 BAR at 15 bps, active
//     logs    : rounds 4
//     escrow  : 100000 FOO, 148 BAR, pending execution fee 0 FOO / 147 BAR
// [INFO] Alice was paid 295907 BAR and charged 444 BAR of the 296352 BAR credited in rounds 1-3
//
// [SCENARIO] 4. DCA execute halt: round 4 cannot run and no fee moves
// [INFO] SetHalted dca/execute true by admin
//     halted  : {"execute":true,"withdraw":false}
// [INFO] GetExecutableGroups: none
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021]"
// [INFO] Round stays 3; protocol_fee, escrow and the 147 BAR pending fee unchanged
//
// [SCENARIO] 5. Resume: the stalled round 4 runs once and forwards exactly the pending fee
// [INFO] SetHalted dca/execute false by admin
//     halted  : {"execute":false,"withdraw":false}
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 97254
//     round   : 4, sold 100000 FOO, swap out 97254 BAR, max order fee rate 15 bps, pending execution fee forwarded 147 BAR
//     orders  : receive 97254 BAR before their execution fees, next round at 1234568160
//     escrow  : 0 FOO, 97255 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper (same round again)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] Claim order #1 by alice
//     paid    : 97108 BAR to alice, 393015 BAR claimed in total, execution fee 590 BAR at 15 bps, completed
//     escrow  : 0 FOO, 147 BAR, pending execution fee 0 FOO / 146 BAR
//
// [SCENARIO] 6. Bob's 2-round order: the protocol fee halt covers its final round
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 2 rounds, execution fee 15 bps
//     order   : #2 in FOO>BAR:60:0, rounds 5-6, deposit 200000 FOO, next round at 1234568100
//     logs    : rounds 5-6
//     escrow  : 200000 FOO, 147 BAR, pending execution fee 0 FOO / 146 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 96504
//     round   : 5, sold 100000 FOO, swap out 96504 BAR, max order fee rate 15 bps, pending execution fee forwarded 146 BAR
//     orders  : receive 96504 BAR before their execution fees, next round at 1234568160
//     escrow  : 100000 FOO, 96505 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 96359 BAR to bob, 96359 BAR claimed in total, execution fee 144 BAR at 15 bps, active
//     logs    : rounds 5-6
//     escrow  : 100000 FOO, 146 BAR, pending execution fee 0 FOO / 144 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 95763
//     round   : 6, sold 100000 FOO, swap out 95763 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 95763 BAR before their execution fees, next round at 1234568220
//     escrow  : 0 FOO, 95909 BAR, pending execution fee 0 FOO / 144 BAR
// [INFO] The minute group is idle after its final round
//     pending : execution fee 144 BAR
//
// [SCENARIO] 7. Bob's claim during the halt deletes the last order; the fees stay pending
// [INFO] Claim order #2 by bob
//     paid    : 95619 BAR to bob, 191978 BAR claimed in total, execution fee 288 BAR at 15 bps, completed
//     escrow  : 0 FOO, 290 BAR, pending execution fee 0 FOO / 288 BAR
// [INFO] BAR escrow 290 BAR = pending execution fee 288 BAR + dust 2 BAR
//
// [SCENARIO] 8. Resume with no round scheduled: the fee is not forwarded
// [INFO] GnoSwap protocol fee halt false
// [INFO] GetExecutableGroups: none
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper (idle group)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] Pending execution fee is still 288 BAR; protocol_fee unchanged
//
// [SCENARIO] 9. Carol's hourly FOO>BAR round forwards the old fee once and is not charged for it
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 100000 FOO per round, 1 rounds, execution fee 15 bps
//     order   : #3 in FOO>BAR:3600:0, rounds 1, deposit 100000 FOO, next round at 1234569600
//     logs    : rounds 1
//     escrow  : 100000 FOO, 290 BAR, pending execution fee 0 FOO / 288 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 95030
//     round   : 1, sold 100000 FOO, swap out 95030 BAR, max order fee rate 15 bps, pending execution fee forwarded 288 BAR
//     orders  : receive 95030 BAR before their execution fees, next round at 1234573200
//     escrow  : 0 FOO, 95032 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received the held 288 BAR; carol's orders were credited the whole 95030 BAR
// [INFO] Claim order #3 by carol
//     paid    : 94887 BAR to carol, 94887 BAR claimed in total, execution fee 142 BAR at 15 bps, completed
//     escrow  : 0 FOO, 145 BAR, pending execution fee 0 FOO / 142 BAR
// [INFO] CollectPendingExecutionFee BAR by carol
//     fee     : forwarded 142 BAR, pending 0 BAR
//     escrow  : 0 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR escrow 3 BAR is only the two groups' dust
//
// [SCENARIO] done
