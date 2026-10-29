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
// [SCENARIO] 1. Invalid rates and non-admin callers are rejected
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-027] invalid execution fee rate"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-027]"
// [EXPECT] reverted with "unauthorized"
// [SCENARIO] 2. Each round collects exactly the rate in effect, all of it at protocol_fee
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12967
//     round   : 1, sold 13000 FOO, swap out 12967 BAR, router fee 19 BAR, execution fee 0 BAR
//     orders  : receive 12967 BAR, next round at 1234567980
//     escrow  : 91000 FOO, 12967 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 1 rate 0 swapOut 12967 executionFee 0 routerFee 19 out 12967
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12954
//     round   : 2, sold 13000 FOO, swap out 12954 BAR, router fee 19 BAR, execution fee 129 BAR
//     orders  : receive 12825 BAR, next round at 1234568040
//     escrow  : 78000 FOO, 25792 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 2 rate 100 swapOut 12954 executionFee 129 routerFee 19 out 12825
// [INFO] SetExecutionFeeRate 250 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12940
//     round   : 3, sold 13000 FOO, swap out 12940 BAR, router fee 19 BAR, execution fee 323 BAR
//     orders  : receive 12617 BAR, next round at 1234568100
//     escrow  : 65000 FOO, 38409 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 3 rate 250 swapOut 12940 executionFee 323 routerFee 19 out 12617
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12927
//     round   : 4, sold 13000 FOO, swap out 12927 BAR, router fee 19 BAR, execution fee 1292 BAR
//     orders  : receive 11635 BAR, next round at 1234568160
//     escrow  : 52000 FOO, 50044 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 4 rate 1000 swapOut 12927 executionFee 1292 routerFee 19 out 11635
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12914
//     round   : 5, sold 13000 FOO, swap out 12914 BAR, router fee 19 BAR, execution fee 0 BAR
//     orders  : receive 12914 BAR, next round at 1234568220
//     escrow  : 39000 FOO, 62958 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 5 rate 0 swapOut 12914 executionFee 0 routerFee 19 out 12914
// [SCENARIO] 3. GnoSwap protocol fee halt: the 5% execution fee is held pending
// [INFO] SetExecutionFeeRate 500 bps
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12901
//     round   : 6, sold 13000 FOO, swap out 12901 BAR, router fee 19 BAR, execution fee 645 BAR
//     orders  : receive 12256 BAR, next round at 1234568280
//     escrow  : 26000 FOO, 75859 BAR, pending execution fee 0 FOO / 645 BAR
// [INFO] pending after the halted round: 645 router pending: 19
// [SCENARIO] 4. The unhalted round at 3% forwards the pending fees and its own
// [INFO] SetExecutionFeeRate 300 bps
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13000, amountOutMin 12888
//     round   : 7, sold 13000 FOO, swap out 12888 BAR, router fee 19 BAR, execution fee 386 BAR
//     orders  : receive 12502 BAR, next round at 1234568340
//     escrow  : 13000 FOO, 87716 BAR, pending execution fee 0 FOO / 0 BAR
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
// [INFO] alice paid 77376 bob paid 23213 dust 1
// [SCENARIO] done
