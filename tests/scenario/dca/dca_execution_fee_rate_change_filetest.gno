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
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob           runtime.Realm
	aliceOrder, bobOrder *h.Order
	haltedRound          h.RoundQuote
)

func main(cur realm) {
	setup(cur)
	rejectInvalidRatesAndCallers(cur)
	collectTheRateInEffect(cur)
	holdFeesWhileProtocolFeeHalted(cur)
	forwardPendingFeesAfterTheHalt(cur)
	claimNetOutput(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob = h.User("alice"), h.User("bob")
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
	h.Aborts("[GNOSWAP-ORDER-DCA-027] invalid execution fee rate", func() { dca.SetExecutionFeeRate(cross(cur), 1001) })
	h.Info("SetExecutionFeeRate -1 bps by admin")
	h.Aborts("[GNOSWAP-ORDER-DCA-027]", func() { dca.SetExecutionFeeRate(cross(cur), -1) })
	testing.SetRealm(alice)
	h.Info("SetExecutionFeeRate 100 bps by alice (not admin)")
	h.Aborts("unauthorized", func() { dca.SetExecutionFeeRate(cross(cur), 100) })
	h.Eq(int64(15), h.Config().ExecutionFeeRate())
	h.Info(ufmt.Sprintf("Execution fee rate stays %d bps", h.Config().ExecutionFeeRate()))
	println()
}

func collectTheRateInEffect(cur realm) {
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

		h.Info(ufmt.Sprintf("Round %d at %d bps: swap out %d BAR, execution fee %d BAR, router fee %d BAR, orders receive %d BAR",
			i+1, rate, r.SwapOut, r.ExecutionFee, r.RouterFee, out))
	}

	println()
}

func holdFeesWhileProtocolFeeHalted(cur realm) {
	println("[SCENARIO] 3. GnoSwap protocol fee halt: the 5% execution fee is held pending")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 500)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(groupID)

	haltedRound = h.Quote(groupID)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(haltedRound.ExecutionFee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Info(ufmt.Sprintf("Pending after the halted round: execution fee %d BAR, router fee %d BAR", haltedRound.ExecutionFee, haltedRound.RouterFee))
	println()
}

func forwardPendingFeesAfterTheHalt(cur realm) {
	println("[SCENARIO] 4. The unhalted round at 3% forwards the pending fees and its own")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 300)
	h.SetProtocolFeeHalted(0, cur, false)
	h.SkipToNext(groupID)

	r2 := h.Quote(groupID)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	forwarded := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) - pfBefore
	h.Eq(haltedRound.ExecutionFee+haltedRound.RouterFee+r2.ExecutionFee+r2.RouterFee, forwarded)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Info(ufmt.Sprintf("protocol_fee received %d BAR: the pending fees and this round's fees", forwarded))
	println()
}

func claimNetOutput(cur realm) {
	println("[SCENARIO] 5. Claims pay the net output of every round")

	g := h.ModelGroup(groupID)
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
	h.Info(ufmt.Sprintf("Total: alice was paid %d BAR, bob was paid %d BAR, %d BAR dust stays in escrow", aliceOrder.Paid, bobOrder.Paid, h.Escrow(h.BarPath)))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 8 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-8, deposit 80000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7-8
//     escrow  : 80000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 8 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-8, deposit 24000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7-8
//     escrow  : 104000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. Invalid rates and non-admin callers are rejected
// [INFO] SetExecutionFeeRate 1001 bps by admin (above the 1000 bps maximum)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-027] invalid execution fee rate"
// [INFO] SetExecutionFeeRate -1 bps by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-027]"
// [INFO] SetExecutionFeeRate 100 bps by alice (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] Execution fee rate stays 15 bps
//
// [SCENARIO] 2. Each round collects exactly the rate in effect, all of it at protocol_fee
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12967
//     round   : 1, sold 13000 FOO, swap out 12967 BAR, router fee 19 BAR, execution fee 0 BAR
//     orders  : receive 12967 BAR, next round at 1234567980
//     escrow  : 91000 FOO, 12967 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1 at 0 bps: swap out 12967 BAR, execution fee 0 BAR, router fee 19 BAR, orders receive 12967 BAR
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12954
//     round   : 2, sold 13000 FOO, swap out 12954 BAR, router fee 19 BAR, execution fee 129 BAR
//     orders  : receive 12825 BAR, next round at 1234568040
//     escrow  : 78000 FOO, 25792 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2 at 100 bps: swap out 12954 BAR, execution fee 129 BAR, router fee 19 BAR, orders receive 12825 BAR
// [INFO] SetExecutionFeeRate 250 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12940
//     round   : 3, sold 13000 FOO, swap out 12940 BAR, router fee 19 BAR, execution fee 323 BAR
//     orders  : receive 12617 BAR, next round at 1234568100
//     escrow  : 65000 FOO, 38409 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3 at 250 bps: swap out 12940 BAR, execution fee 323 BAR, router fee 19 BAR, orders receive 12617 BAR
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12927
//     round   : 4, sold 13000 FOO, swap out 12927 BAR, router fee 19 BAR, execution fee 1292 BAR
//     orders  : receive 11635 BAR, next round at 1234568160
//     escrow  : 52000 FOO, 50044 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4 at 1000 bps: swap out 12927 BAR, execution fee 1292 BAR, router fee 19 BAR, orders receive 11635 BAR
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12914
//     round   : 5, sold 13000 FOO, swap out 12914 BAR, router fee 19 BAR, execution fee 0 BAR
//     orders  : receive 12914 BAR, next round at 1234568220
//     escrow  : 39000 FOO, 62958 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5 at 0 bps: swap out 12914 BAR, execution fee 0 BAR, router fee 19 BAR, orders receive 12914 BAR
//
// [SCENARIO] 3. GnoSwap protocol fee halt: the 5% execution fee is held pending
// [INFO] SetExecutionFeeRate 500 bps
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12901
//     round   : 6, sold 13000 FOO, swap out 12901 BAR, router fee 19 BAR, execution fee 645 BAR
//     orders  : receive 12256 BAR, next round at 1234568280
//     escrow  : 26000 FOO, 75859 BAR, pending execution fee 0 FOO / 645 BAR
// [INFO] Pending after the halted round: execution fee 645 BAR, router fee 19 BAR
//
// [SCENARIO] 4. The unhalted round at 3% forwards the pending fees and its own
// [INFO] SetExecutionFeeRate 300 bps
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12888
//     round   : 7, sold 13000 FOO, swap out 12888 BAR, router fee 19 BAR, execution fee 386 BAR
//     orders  : receive 12502 BAR, next round at 1234568340
//     escrow  : 13000 FOO, 87716 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 1069 BAR: the pending fees and this round's fees
//
// [SCENARIO] 5. Claims pay the net output of every round
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12874
//     round   : 8, sold 13000 FOO, swap out 12874 BAR, router fee 19 BAR, execution fee 0 BAR
//     orders  : receive 12874 BAR, next round at 1234568400
//     escrow  : 0 FOO, 100590 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 77376 BAR to alice, 77376 BAR claimed in total, completed
//     escrow  : 0 FOO, 23214 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 23213 BAR to bob, 23213 BAR claimed in total, completed
//     escrow  : 0 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: alice was paid 77376 BAR, bob was paid 23213 BAR, 1 BAR dust stays in escrow
//
// [SCENARIO] done
