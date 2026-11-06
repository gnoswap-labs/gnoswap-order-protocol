// PKGPATH: gno.land/r/demo/main

// DCA order - protocol fee collection after a halt is lifted, at the
// default 15 bps execution fee.
//
// A GnoSwap protocol fee halt lets rounds run but keeps the round's
// execution fee and router fee pending; the next round after the resume
// forwards them once together with its own fees. A DCA execute halt
// (gno.land/r/gnoswap/order/halt) stops rounds, so no fee moves; after the
// resume the stalled round runs once and pays exactly its own fees.
//
// A fee held during a group's final round stays pending, apart from user
// payouts, while the group is idle: lifting the halt alone does not forward
// it. The next round of another group with the same output token forwards
// it once, and that group's orders are not charged for it.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/halt"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const ape int64 = 100_000

var (
	minuteGroup = h.FooBar(h.Minute)
	hourGroup   = h.FooBar(h.Hour)

	alice runtime.Realm
	bob   runtime.Realm
	carol runtime.Realm

	aliceOrder *h.Order
	bobOrder   *h.Order
	carolOrder *h.Order

	// Fees of the round run during the protocol fee halt.
	haltedRound h.RoundQuote
	// Fees of the final round of the minute group, held pending.
	finalRound h.RoundQuote
	// BAR the minute group's orders were credited but never paid.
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
	h.Eq(int64(15), h.Config().ExecutionFeeRate())
	h.Info("Default execution fee rate: 15 bps")

	alice = h.User("alice")
	bob = h.User("bob")
	carol = h.User("carol")

	println()
}

func collectFeesBeforeTheHalt(cur realm) {
	println("[SCENARIO] 1. Alice's 4-round order: round 1 sends its fees to protocol_fee")
	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, ape, 4)

	h.SkipToNext(minuteGroup)

	r := h.Quote(minuteGroup)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, minuteGroup)

	collected := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) - pfBefore
	h.Eq(r.RouterFee+r.ExecutionFee, collected)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	printCollected(collected, r.RouterFee, r.ExecutionFee)
	println()
}

func holdFeesDuringTheProtocolFeeHalt(cur realm) {
	println("[SCENARIO] 2. GnoSwap protocol fee halt: round 2 runs, its fees stay pending")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(minuteGroup)

	haltedRound = h.Quote(minuteGroup)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, minuteGroup)

	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(haltedRound.ExecutionFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(haltedRound.ExecutionFee, h.PendingExecutionFee(h.BarPath))
	h.Eq(haltedRound.RouterFee, h.RouterPendingFee(h.BarPath))
	h.Info("protocol_fee received nothing")
	h.Detail("pending", "execution fee "+amount(haltedRound.ExecutionFee)+", router fee "+amount(haltedRound.RouterFee))
	println()
}

func forwardHeldFeesAfterTheResume(cur realm) {
	println("[SCENARIO] 3. Resume: round 3 forwards the held fees once with its own")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, false)
	h.SkipToNext(minuteGroup)

	r := h.Quote(minuteGroup)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	_, out := h.Execute(0, cur, minuteGroup)

	collected := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) - pfBefore
	h.Eq(haltedRound.RouterFee+haltedRound.ExecutionFee+r.RouterFee+r.ExecutionFee, collected)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(r.SwapOut-r.ExecutionFee, out)
	h.Info(ufmt.Sprintf("protocol_fee received %s", amount(collected)))
	h.Detail("held", "router fee "+amount(haltedRound.RouterFee)+", execution fee "+amount(haltedRound.ExecutionFee))
	h.Detail("round 3", "router fee "+amount(r.RouterFee)+", execution fee "+amount(r.ExecutionFee))

	// The halt only delayed the fees: alice's payout is every round's
	// output less its own execution fee, floored.
	g := h.ModelGroup(minuteGroup)

	testing.SetRealm(alice)

	paid := h.Claim(0, cur, aliceOrder)
	h.Ok(paid <= g.TotalOut && g.TotalOut-paid <= int64(g.Round), "alice is paid the orders' output of rounds 1-3 less dust")
	h.Info(ufmt.Sprintf("Alice was paid %s of the %s credited in rounds 1-3", amount(paid), amount(g.TotalOut)))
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
	round := h.MustGroup(dca.GetGroup(minuteGroup)).Round()

	testing.SetRealm(h.KeeperRealm)
	h.Info("ExecuteGroup " + h.Label(minuteGroup) + " by keeper")
	h.Aborts("[GNOSWAP-ORDER-DCA-031]", func() { dca.ExecuteGroup(cross(cur), minuteGroup, 0, 0, 0) })

	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(escrowFoo, h.Escrow(h.FooPath))
	h.Eq(escrowBar, h.Escrow(h.BarPath))
	h.Eq(round, h.MustGroup(dca.GetGroup(minuteGroup)).Round())
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.CheckAll()
	h.Info(ufmt.Sprintf("Round stays %d; protocol_fee, escrow and pending fees unchanged", round))
	println()
}

func runTheStalledRoundAfterTheResume(cur realm) {
	println("[SCENARIO] 5. Resume: the stalled round 4 runs once and pays exactly its own fees")
	testing.SetRealm(h.AdminRealm)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, false)
	h.Info("SetHalted dca/execute false by admin")
	h.Detail("halted", halt.GetHaltedJSON(halt.TargetDCA))
	h.Eq(minuteGroup, h.DueIDs(dca.GetExecutableGroups("", 10)))

	r := h.Quote(minuteGroup)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, minuteGroup)

	collected := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) - pfBefore
	h.Eq(r.RouterFee+r.ExecutionFee, collected)
	printCollected(collected, r.RouterFee, r.ExecutionFee)

	h.Info("ExecuteGroup " + h.Label(minuteGroup) + " by keeper (same round again)")
	h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), minuteGroup, 0, 0, 0) })
	h.Eq(collected, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfBefore)

	// Round 4 was alice's last: her final claim completes the order.
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	h.Ok(!h.OrderExists(aliceOrder.ID), "alice's order completed")
	println()
}

func holdTheFinalRoundFees(cur realm) {
	println("[SCENARIO] 6. Bob's 2-round order: the protocol fee halt covers its final round")
	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, ape, 2)

	h.SkipToNext(minuteGroup)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, minuteGroup)

	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(minuteGroup)

	finalRound = h.Quote(minuteGroup)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, minuteGroup)

	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(finalRound.ExecutionFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(int64(0), h.ModelGroup(minuteGroup).OrderAmount())
	h.Info("The minute group is idle after its final round")
	h.Detail("pending", "execution fee "+amount(finalRound.ExecutionFee)+", router fee "+amount(finalRound.RouterFee))
	println()
}

func settleEveryOrderWhileTheFeeIsPending(cur realm) {
	println("[SCENARIO] 7. Bob's claim deletes the last order; the pending fee stays apart from payouts")
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob's order completed")

	g := h.ModelGroup(minuteGroup)
	h.Eq(int64(0), g.ActiveCount())

	// Every order is settled: the BAR escrow is the pending fee and the
	// rounding dust the orders were credited but not paid.
	minuteDust = g.TotalOut - h.TotalPaid(h.BarPath)
	h.Ok(minuteDust >= 0 && minuteDust <= int64(g.Round), "dust is at most a unit per round")
	h.Eq(finalRound.ExecutionFee+minuteDust, h.Escrow(h.BarPath))
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Info(ufmt.Sprintf("BAR escrow %s = pending execution fee %s + dust %s",
		amount(h.Escrow(h.BarPath)), amount(finalRound.ExecutionFee), amount(minuteDust)))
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
	h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), minuteGroup, 0, 0, 0) })

	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(finalRound.ExecutionFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(finalRound.ExecutionFee+minuteDust, h.Escrow(h.BarPath))
	h.CheckAll()
	h.Info("Pending execution fee is still " + amount(finalRound.ExecutionFee) + "; protocol_fee unchanged")
	println()
}

func forwardThePendingFeeThroughAnotherGroup(cur realm) {
	println("[SCENARIO] 9. Carol's hourly FOO>BAR round forwards the old fee once and is not charged for it")
	testing.SetRealm(carol)

	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Hour, 0, ape, 1)

	h.SkipToNext(hourGroup)

	r := h.Quote(hourGroup)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	_, out := h.Execute(0, cur, hourGroup)

	// Carol's orders receive the swap output less only their own fee.
	h.Eq(r.SwapOut-r.ExecutionFee, out)

	collected := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) - pfBefore
	h.Eq(finalRound.RouterFee+finalRound.ExecutionFee+r.RouterFee+r.ExecutionFee, collected)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Info(ufmt.Sprintf("protocol_fee received %s", amount(collected)))
	h.Detail("held", "router fee "+amount(finalRound.RouterFee)+", execution fee "+amount(finalRound.ExecutionFee))
	h.Detail("hourly", "router fee "+amount(r.RouterFee)+", execution fee "+amount(r.ExecutionFee))

	testing.SetRealm(carol)

	paid := h.Claim(0, cur, carolOrder)
	h.Ok(paid <= out && out-paid <= 1, "carol is paid her round's output less dust")
	h.Ok(!h.OrderExists(carolOrder.ID), "carol's order completed")

	// Forwarded once: the next round of the hourly group has nothing old to send.
	h.Eq(minuteDust+out-paid, h.Escrow(h.BarPath))
	h.Info(ufmt.Sprintf("BAR escrow %s is only the two groups' dust", amount(h.Escrow(h.BarPath))))
	println()
}

func printCollected(collected int64, routerFee int64, executionFee int64) {
	h.Info(ufmt.Sprintf("protocol_fee received %s", amount(collected)))
	h.Detail("fees", "router fee "+amount(routerFee)+", execution fee "+amount(executionFee))
}

func amount(v int64) string { return h.Amount(v, h.BarPath) }

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] Default execution fee rate: 15 bps
//
// [SCENARIO] 1. Alice's 4-round order: round 1 sends its fees to protocol_fee
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 400000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 400000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 99409
//     round   : 1, sold 100000 FOO, swap out 99409 BAR, router fee 149 BAR, execution fee 149 BAR
//     orders  : receive 99260 BAR, next round at 1234567980
//     escrow  : 300000 FOO, 99260 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 298 BAR
//     fees    : router fee 149 BAR, execution fee 149 BAR
//
// [SCENARIO] 2. GnoSwap protocol fee halt: round 2 runs, its fees stay pending
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 98633
//     round   : 2, sold 100000 FOO, swap out 98633 BAR, router fee 148 BAR, execution fee 147 BAR
//     orders  : receive 98486 BAR, next round at 1234568040
//     escrow  : 200000 FOO, 197893 BAR, pending execution fee 0 FOO / 147 BAR
// [INFO] protocol_fee received nothing
//     pending : execution fee 147 BAR, router fee 148 BAR
//
// [SCENARIO] 3. Resume: round 3 forwards the held fees once with its own
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 97866
//     round   : 3, sold 100000 FOO, swap out 97866 BAR, router fee 147 BAR, execution fee 146 BAR
//     orders  : receive 97720 BAR, next round at 1234568100
//     escrow  : 100000 FOO, 295466 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 588 BAR
//     held    : router fee 148 BAR, execution fee 147 BAR
//     round 3 : router fee 147 BAR, execution fee 146 BAR
// [INFO] Claim order #1 by alice
//     paid    : 295465 BAR to alice, 295465 BAR claimed in total, active
//     logs    : rounds 4
//     escrow  : 100000 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Alice was paid 295465 BAR of the 295466 BAR credited in rounds 1-3
//
// [SCENARIO] 4. DCA execute halt: round 4 cannot run and no fee moves
// [INFO] SetHalted dca/execute true by admin
//     halted  : {"execute":true,"withdraw":false}
// [INFO] GetExecutableGroups: none
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-031]"
// [INFO] Round stays 3; protocol_fee, escrow and pending fees unchanged
//
// [SCENARIO] 5. Resume: the stalled round 4 runs once and pays exactly its own fees
// [INFO] SetHalted dca/execute false by admin
//     halted  : {"execute":false,"withdraw":false}
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 97109
//     round   : 4, sold 100000 FOO, swap out 97109 BAR, router fee 145 BAR, execution fee 145 BAR
//     orders  : receive 96964 BAR, next round at 1234568160
//     escrow  : 0 FOO, 96965 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 290 BAR
//     fees    : router fee 145 BAR, execution fee 145 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper (same round again)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [INFO] Claim order #1 by alice
//     paid    : 96963 BAR to alice, 392428 BAR claimed in total, completed
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 6. Bob's 2-round order: the protocol fee halt covers its final round
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 5-6, deposit 200000 FOO, next round at 1234568100
//     logs    : rounds 5-6
//     escrow  : 200000 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 96360
//     round   : 5, sold 100000 FOO, swap out 96360 BAR, router fee 144 BAR, execution fee 144 BAR
//     orders  : receive 96216 BAR, next round at 1234568160
//     escrow  : 100000 FOO, 96218 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 95620
//     round   : 6, sold 100000 FOO, swap out 95620 BAR, router fee 143 BAR, execution fee 143 BAR
//     orders  : receive 95477 BAR, next round at 1234568220
//     escrow  : 0 FOO, 191838 BAR, pending execution fee 0 FOO / 143 BAR
// [INFO] The minute group is idle after its final round
//     pending : execution fee 143 BAR, router fee 143 BAR
//
// [SCENARIO] 7. Bob's claim deletes the last order; the pending fee stays apart from payouts
// [INFO] Claim order #2 by bob
//     paid    : 191692 BAR to bob, 191692 BAR claimed in total, completed
//     escrow  : 0 FOO, 146 BAR, pending execution fee 0 FOO / 143 BAR
// [INFO] BAR escrow 146 BAR = pending execution fee 143 BAR + dust 3 BAR
//
// [SCENARIO] 8. Resume with no round scheduled: the fee is not forwarded
// [INFO] GnoSwap protocol fee halt false
// [INFO] GetExecutableGroups: none
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper (idle group)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
// [INFO] Pending execution fee is still 143 BAR; protocol_fee unchanged
//
// [SCENARIO] 9. Carol's hourly FOO>BAR round forwards the old fee once and is not charged for it
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 100000 FOO per round, 1 rounds
//     order   : #3 in FOO>BAR:3600:0, rounds 1, deposit 100000 FOO, next round at 1234569600
//     logs    : rounds 1
//     escrow  : 100000 FOO, 146 BAR, pending execution fee 0 FOO / 143 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 94888
//     round   : 1, sold 100000 FOO, swap out 94888 BAR, router fee 142 BAR, execution fee 142 BAR
//     orders  : receive 94746 BAR, next round at 1234573200
//     escrow  : 0 FOO, 94749 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 570 BAR
//     held    : router fee 143 BAR, execution fee 143 BAR
//     hourly  : router fee 142 BAR, execution fee 142 BAR
// [INFO] Claim order #3 by carol
//     paid    : 94745 BAR to carol, 94745 BAR claimed in total, completed
//     escrow  : 0 FOO, 4 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR escrow 4 BAR is only the two groups' dust
//
// [SCENARIO] done
