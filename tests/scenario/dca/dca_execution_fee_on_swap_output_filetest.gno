// PKGPATH: gno.land/r/demo/main

// DCA order - the execution fee is taken from each order's payout, not from
// the round's swap output. CreateOrder escrows exactly the order input and a
// cancel before any round returns all of it. Each round swaps the whole
// input on the pool directly, without the router, charges no fee, and
// credits the whole pool output to the orders; the executor receives
// nothing in either token. Each payout charges the order's own rate,
// snapshotted at CreateOrder, on its lifetime gross output and holds the fee
// pending in the order's output token; the next round of that output token
// forwards it to protocol_fee. The rate defaults to 15 bps and is bounded by
// [0, 1000], the router's own SetSwapFee bound; the router swap fee, even at
// 10%, is never taken from a round. Orders at 15 bps, 10% and 0 share the
// groups of both directions, and each pays exactly its own rate.

package main

import (
	"chain/runtime"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	router "gno.land/r/gnoswap/router"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	fooBar = h.FooBar(h.Minute)
	barFoo = h.BarFoo(h.Minute)

	alice, bob, carol, dave, erin              runtime.Realm
	aliceOrder, bobOrder, daveOrder, erinOrder *h.Order

	pfFooStart, pfBarStart int64
)

func main(cur realm) {
	setup(cur)
	depositTheInputWithoutCreationFee(cur)
	creditWholeSwapOutput(cur)
	chargeEachPayoutItsRate(cur)
	forwardPendingByNextRound(cur)
	boundRateLikeRouterSwapFee(cur)
	chargeTenPercentOnlyToNewOrders(cur)
	payWholeOutputAtZeroRate(cur)
	claimNetOutput(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob, carol = h.User("alice"), h.User("bob"), h.User("carol")
	dave, erin = h.User("dave"), h.User("erin")
	pfFooStart = h.BalanceOf(h.FooPath, h.ProtocolFeeAddr)
	pfBarStart = h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	println()
}

func depositTheInputWithoutCreationFee(cur realm) {
	println("[SCENARIO] 1. No creation fee: the deposit is the input, and a cancel returns all of it")

	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1001, 3)
	h.Eq(int64(3003), h.Escrow(h.FooPath))

	refund, claimed := h.Cancel(0, cur, carolOrder)
	h.Eq(int64(3003), refund)
	h.Eq(int64(0), claimed)
	h.Eq(int64(0), carolOrder.Fee)
	h.Eq(int64(3003), h.BalanceOf(h.FooPath, carol.Address()))
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))

	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100_000, 4)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.BarPath, h.FooPath, h.Minute, 0, 70_000, 4)

	h.Eq(int64(15), aliceOrder.Rate)
	h.Eq(int64(15), bobOrder.Rate)

	println()
}

func creditWholeSwapOutput(cur realm) {
	println("[SCENARIO] 2. Default 15 bps: round 1 swaps the whole input and credits the whole output")

	h.Eq(int64(15), h.Config().ExecutionFeeRate())
	h.Info("GetConfig: executionFeeRate 15 bps by default")
	h.SkipToNext(fooBar)

	for _, gid := range []string{fooBar, barFoo} {
		r := round(cur, gid)
		// The quote bounds the fees the orders' payouts can take: 15 bps.
		h.Eq(int64(15), r.MaxFeeRate)
		h.Eq(r.SwapOut-r.SwapOut*(h.BPS-15)/h.BPS, r.ExecutionFee)
	}

	println()
}

func chargeEachPayoutItsRate(cur realm) {
	println("[SCENARIO] 3. Each claim charges 15 bps of its own gross output and holds it pending")

	testing.SetRealm(alice)
	claim(cur, aliceOrder)
	testing.SetRealm(bob)
	claim(cur, bobOrder)

	h.Eq(aliceOrder.Fee, dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.Eq(bobOrder.Fee, dca.GetPendingExecutionFeeAmount(h.FooPath))

	println()
}

func forwardPendingByNextRound(cur realm) {
	println("[SCENARIO] 4. Round 2 of each group forwards the pending fee of its output token only")

	h.SkipToNext(fooBar)

	pendingFoo := dca.GetPendingExecutionFeeAmount(h.FooPath)

	round(cur, fooBar) // BAR output: forwards the BAR fee
	h.Eq(pendingFoo, dca.GetPendingExecutionFeeAmount(h.FooPath))
	h.Eq(pfBarStart+aliceOrder.Fee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(pfFooStart, h.BalanceOf(h.FooPath, h.ProtocolFeeAddr))

	round(cur, barFoo) // FOO output: forwards the FOO fee
	h.Eq(pfFooStart+bobOrder.Fee, h.BalanceOf(h.FooPath, h.ProtocolFeeAddr))
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.FooPath))
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))

	// Alice claims round 2: her lifetime fee stays 15 bps of her lifetime
	// gross output, held pending for round 3.
	testing.SetRealm(alice)
	claim(cur, aliceOrder)

	println()
}

func boundRateLikeRouterSwapFee(cur realm) {
	println("[SCENARIO] 5. The bound is 10%: 1000 bps accepted, 1001 rejected")

	h.Eq(int64(1000), pdca.MaxExecutionFeeRate)
	testing.SetRealm(h.AdminRealm)
	h.Info("SetExecutionFeeRate 1001 bps by admin")
	h.Aborts("[GNOSWAP-ORDER-DCA-018]", func() { dca.SetExecutionFeeRate(cross(cur), 1001) })
	h.Eq(uint64(15), router.GetSwapFee())
	router.SetSwapFee(cross(cur), 1000)
	h.Info(ufmt.Sprintf("router.SetSwapFee 1000 bps by admin: router swap fee is now %d bps", router.GetSwapFee()))
	h.SetExecutionFeeRate(0, cur, 1000)

	// Existing orders keep the rate they were created with.
	h.Eq(int64(15), h.MustOrder(dca.GetOrder(aliceOrder.ID)).ExecutionFeeRate())
	h.Eq(int64(15), h.MustOrder(dca.GetOrder(bobOrder.ID)).ExecutionFeeRate())
	h.Eq(int64(15), h.QuotedMaxRate(fooBar))

	println()
}

func chargeTenPercentOnlyToNewOrders(cur realm) {
	println("[SCENARIO] 6. Dave joins at 10%: the round is untouched by the router fee, only dave pays 10%")

	testing.SetRealm(dave)

	daveOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100_000, 2)
	h.Eq(int64(1000), daveOrder.Rate)
	// Dave raises the group's bound; the quote's fee is now its 10% bound.
	h.Eq(int64(1000), h.QuotedMaxRate(fooBar))

	h.SkipToNext(fooBar)

	r := round(cur, fooBar)
	h.Eq(int64(1000), r.MaxFeeRate)
	h.Eq(r.SwapOut-r.SwapOut*9/10, r.ExecutionFee)
	h.Eq(r.SwapOut*9/10, r.OrderOut)
	round(cur, barFoo)

	// Alice and dave sold the same input this round: equal gross output,
	// fees at 15 bps and at 10%. Alice's earlier claims may carry a remainder
	// below one unit, which can add one unit to hers.
	carried := aliceOrder.OwedGross() - daveOrder.OwedGross()
	h.Ok(carried >= 0 && carried <= 1, "equal gross output up to a carried unit")

	testing.SetRealm(alice)

	aliceFee := claim(cur, aliceOrder)

	testing.SetRealm(dave)

	daveFee := claim(cur, daveOrder)
	h.Ok(daveFee > aliceFee*60, "dave pays 10%, alice 15 bps")

	println()
}

func payWholeOutputAtZeroRate(cur realm) {
	println("[SCENARIO] 7. Erin joins at a zero rate: her payout is her whole gross output")

	testing.SetRealm(h.AdminRealm)
	router.SetSwapFee(cross(cur), 15)
	h.Info(ufmt.Sprintf("router.SetSwapFee 15 bps by admin: router swap fee is now %d bps", router.GetSwapFee()))
	h.SetExecutionFeeRate(0, cur, 0)

	testing.SetRealm(erin)

	erinOrder = h.Create(0, cur, h.BarPath, h.FooPath, h.Minute, 0, 70_000, 1)
	h.Eq(int64(0), erinOrder.Rate)
	// Bob still sells at 15 bps: the bound stays.
	h.Eq(int64(15), h.QuotedMaxRate(barFoo))

	h.SkipToNext(fooBar)
	round(cur, fooBar)
	round(cur, barFoo)

	testing.SetRealm(erin)

	gross := erinOrder.OwedGross()
	h.Eq(int64(0), claim(cur, erinOrder))
	h.Eq(gross, erinOrder.Paid)

	println()
}

func claimNetOutput(cur realm) {
	println("[SCENARIO] 8. Claims pay the net output of every round; the fees reach protocol_fee; the keeper holds nothing")

	testing.SetRealm(alice)
	claim(cur, aliceOrder)
	testing.SetRealm(bob)
	claim(cur, bobOrder)
	testing.SetRealm(dave)
	claim(cur, daveOrder)

	// No round is left: anyone forwards the last payouts' fees.
	testing.SetRealm(carol)
	h.CollectPending(0, cur, h.FooPath)
	h.CollectPending(0, cur, h.BarPath)

	for _, o := range []*h.Order{aliceOrder, bobOrder, daveOrder, erinOrder} {
		h.Ok(!o.Active, "every order completed")
		h.Eq((o.Paid+o.Fee)*o.Rate/h.BPS, o.Fee)
	}

	h.Eq(aliceOrder.Fee+daveOrder.Fee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfBarStart)
	h.Eq(bobOrder.Fee+erinOrder.Fee, h.BalanceOf(h.FooPath, h.ProtocolFeeAddr)-pfFooStart)
	// The escrow keeps only rounding dust: the rounds' whole output less
	// every payout and fee, under one unit per order round.
	barDust := h.ModelGroup(fooBar).TotalOut - aliceOrder.Paid - aliceOrder.Fee - daveOrder.Paid - daveOrder.Fee
	fooDust := h.ModelGroup(barFoo).TotalOut - bobOrder.Paid - bobOrder.Fee - erinOrder.Paid - erinOrder.Fee
	h.Eq(barDust, h.Escrow(h.BarPath))
	h.Eq(fooDust, h.Escrow(h.FooPath))
	h.Ok(barDust >= 0 && barDust <= aliceOrder.Rounds+daveOrder.Rounds, "BAR dust is bounded by the order rounds")
	h.Ok(fooDust >= 0 && fooDust <= bobOrder.Rounds+erinOrder.Rounds, "FOO dust is bounded by the order rounds")
	h.Eq(int64(0), h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	h.Info(ufmt.Sprintf("Paid: alice %d BAR (fee %d at 15 bps), dave %d BAR (fee %d at 10%%), bob %d FOO (fee %d at 15 bps), erin %d FOO (fee %d at 0)",
		aliceOrder.Paid, aliceOrder.Fee, daveOrder.Paid, daveOrder.Fee, bobOrder.Paid, bobOrder.Fee, erinOrder.Paid, erinOrder.Fee))
	h.Detail("fees", h.Amount(h.BalanceOf(h.FooPath, h.ProtocolFeeAddr)-pfFooStart, h.FooPath)+", "+
		h.Amount(h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfBarStart, h.BarPath)+" received by protocol_fee")

	println()
}

// round runs a group's round as the keeper and checks that the input left
// the escrow whole, that the whole swap output was credited to the orders,
// that protocol_fee received exactly the fee earlier payouts left pending in
// the output token, and that the keeper received nothing.
func round(cur realm, gid string) h.RoundQuote {
	g := h.ModelGroup(gid)
	r := h.Quote(gid)
	escrowIn := h.Escrow(g.InputToken)
	escrowOut := h.Escrow(g.OutputToken)
	pfOut := h.BalanceOf(g.OutputToken, h.ProtocolFeeAddr)
	pending := dca.GetPendingExecutionFeeAmount(g.OutputToken)

	testing.SetRealm(h.KeeperRealm)

	in, out := h.Execute(0, cur, gid)

	h.Eq(r.AmountIn, in)
	h.Eq(r.SwapOut, out)
	h.Eq(escrowIn-in, h.Escrow(g.InputToken)) // the whole input was swapped
	h.Eq(escrowOut+out-pending, h.Escrow(g.OutputToken))
	h.Eq(pfOut+pending, h.BalanceOf(g.OutputToken, h.ProtocolFeeAddr))
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(g.OutputToken))
	h.Eq(int64(0), h.BalanceOf(g.InputToken, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(g.OutputToken, h.KeeperAddr))
	h.Info(ufmt.Sprintf("round %d of %s credited the whole %s; protocol_fee received the %s pending; the keeper received nothing",
		g.Round, h.Label(gid), h.Amount(out, g.OutputToken), h.Amount(pending, g.OutputToken)))

	return r
}

// claim claims an order as the current caller and checks its execution
// fee against floor((paidGross + gross) * rate / 10000) - floor(paidGross *
// rate / 10000) at the order's own rate; the fee stays pending and
// protocol_fee does not move. It returns the fee.
func claim(cur realm, o *h.Order) int64 {
	token := h.ModelGroup(o.GroupID).OutputToken
	paidGross := o.Paid + o.Fee
	gross := o.OwedGross()
	fee := (paidGross+gross)*o.Rate/h.BPS - paidGross*o.Rate/h.BPS
	pending := dca.GetPendingExecutionFeeAmount(token)
	pf := h.BalanceOf(token, h.ProtocolFeeAddr)

	got := h.Claim(0, cur, o)

	h.Eq(gross-fee, got)
	h.Eq(pending+fee, dca.GetPendingExecutionFeeAmount(token))
	h.Eq(pf, h.BalanceOf(token, h.ProtocolFeeAddr))

	return fee
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 1. No creation fee: the deposit is the input, and a cancel returns all of it
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1001 FOO per round, 3 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3003 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3003 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #1 by carol
//     refund  : 3003 FOO
//     paid    : 0 BAR to carol, 0 BAR claimed in total, execution fee 0 BAR at 15 bps, completed
//     escrow  : 0 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 4 rounds, execution fee 15 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-4, deposit 400000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 400000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : BAR -> FOO, interval 60s, slot offset 0, 70000 BAR per round, 4 rounds, execution fee 15 bps
//     order   : #3 in BAR>FOO:60:0, rounds 1-4, deposit 280000 BAR, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 400000 FOO, 280000 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Default 15 bps: round 1 swaps the whole input and credits the whole output
// [INFO] GetConfig: executionFeeRate 15 bps by default
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 99558
//     round   : 1, sold 100000 FOO, swap out 99558 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 99558 BAR before their execution fees, next round at 1234567980
//     escrow  : 300000 FOO, 379558 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 1 of FOO>BAR:60:0 credited the whole 99558 BAR; protocol_fee received the 0 BAR pending; the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 70000, amountOutMin 70322
//     round   : 1, sold 70000 BAR, swap out 70322 FOO, max order fee rate 15 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 70322 FOO before their execution fees, next round at 1234567980
//     escrow  : 370322 FOO, 309558 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 1 of BAR>FOO:60:0 credited the whole 70322 FOO; protocol_fee received the 0 FOO pending; the keeper received nothing
//
// [SCENARIO] 3. Each claim charges 15 bps of its own gross output and holds it pending
// [INFO] Claim order #2 by alice
//     paid    : 99408 BAR to alice, 99408 BAR claimed in total, execution fee 149 BAR at 15 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 370322 FOO, 210150 BAR, pending execution fee 0 FOO / 149 BAR
// [INFO] Claim order #3 by bob
//     paid    : 70216 FOO to bob, 70216 FOO claimed in total, execution fee 105 FOO at 15 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 300106 FOO, 210150 BAR, pending execution fee 105 FOO / 149 BAR
//
// [SCENARIO] 4. Round 2 of each group forwards the pending fee of its output token only
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 99327
//     round   : 2, sold 100000 FOO, swap out 99327 BAR, max order fee rate 15 bps, pending execution fee forwarded 149 BAR
//     orders  : receive 99327 BAR before their execution fees, next round at 1234568040
//     escrow  : 200106 FOO, 309328 BAR, pending execution fee 105 FOO / 0 BAR
// [INFO] round 2 of FOO>BAR:60:0 credited the whole 99327 BAR; protocol_fee received the 149 BAR pending; the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 70000, amountOutMin 70485
//     round   : 2, sold 70000 BAR, swap out 70485 FOO, max order fee rate 15 bps, pending execution fee forwarded 105 FOO
//     orders  : receive 70485 FOO before their execution fees, next round at 1234568040
//     escrow  : 270486 FOO, 239328 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 2 of BAR>FOO:60:0 credited the whole 70485 FOO; protocol_fee received the 105 FOO pending; the keeper received nothing
// [INFO] Claim order #2 by alice
//     paid    : 99178 BAR to alice, 198586 BAR claimed in total, execution fee 298 BAR at 15 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 270486 FOO, 140150 BAR, pending execution fee 0 FOO / 149 BAR
//
// [SCENARIO] 5. The bound is 10%: 1000 bps accepted, 1001 rejected
// [INFO] SetExecutionFeeRate 1001 bps by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-018]"
// [INFO] router.SetSwapFee 1000 bps by admin: router swap fee is now 1000 bps
// [INFO] SetExecutionFeeRate 1000 bps
//
// [SCENARIO] 6. Dave joins at 10%: the round is untouched by the router fee, only dave pays 10%
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 2 rounds, execution fee 1000 bps
//     order   : #4 in FOO>BAR:60:0, rounds 3-4, deposit 200000 FOO, next round at 1234568040
//     logs    : rounds 3-4
//     escrow  : 470486 FOO, 140150 BAR, pending execution fee 0 FOO / 149 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 200000, amountOutMin 197424
//     round   : 3, sold 200000 FOO, swap out 197424 BAR, max order fee rate 1000 bps, pending execution fee forwarded 149 BAR
//     orders  : receive 197424 BAR before their execution fees, next round at 1234568100
//     escrow  : 270486 FOO, 337425 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 3 of FOO>BAR:60:0 credited the whole 197424 BAR; protocol_fee received the 149 BAR pending; the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 70000, amountOutMin 71200
//     round   : 3, sold 70000 BAR, swap out 71200 FOO, max order fee rate 15 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 71200 FOO before their execution fees, next round at 1234568100
//     escrow  : 341686 FOO, 267425 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 3 of BAR>FOO:60:0 credited the whole 71200 FOO; protocol_fee received the 0 FOO pending; the keeper received nothing
// [INFO] Claim order #2 by alice
//     paid    : 98564 BAR to alice, 297150 BAR claimed in total, execution fee 446 BAR at 15 bps, active
//     logs    : rounds 4
//     escrow  : 341686 FOO, 168861 BAR, pending execution fee 0 FOO / 148 BAR
// [INFO] Claim order #4 by dave
//     paid    : 88840 BAR to dave, 88840 BAR claimed in total, execution fee 9871 BAR at 1000 bps, active
//     logs    : rounds 3-4
//     escrow  : 341686 FOO, 80021 BAR, pending execution fee 0 FOO / 10019 BAR
//
// [SCENARIO] 7. Erin joins at a zero rate: her payout is her whole gross output
// [INFO] router.SetSwapFee 15 bps by admin: router swap fee is now 15 bps
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] CreateOrder by erin
//     input   : BAR -> FOO, interval 60s, slot offset 0, 70000 BAR per round, 1 rounds, execution fee 0 bps
//     order   : #5 in BAR>FOO:60:0, rounds 4, deposit 70000 BAR, next round at 1234568100
//     logs    : rounds 4
//     escrow  : 341686 FOO, 150021 BAR, pending execution fee 0 FOO / 10019 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 200000, amountOutMin 195452
//     round   : 4, sold 200000 FOO, swap out 195452 BAR, max order fee rate 1000 bps, pending execution fee forwarded 10019 BAR
//     orders  : receive 195452 BAR before their execution fees, next round at 1234568160
//     escrow  : 141686 FOO, 335454 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 4 of FOO>BAR:60:0 credited the whole 195452 BAR; protocol_fee received the 10019 BAR pending; the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 140000, amountOutMin 143429
//     round   : 4, sold 140000 BAR, swap out 143429 FOO, max order fee rate 15 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 143429 FOO before their execution fees, next round at 1234568160
//     escrow  : 285115 FOO, 195454 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] round 4 of BAR>FOO:60:0 credited the whole 143429 FOO; protocol_fee received the 0 FOO pending; the keeper received nothing
// [INFO] Claim order #5 by erin
//     paid    : 71714 FOO to erin, 71714 FOO claimed in total, execution fee 0 FOO at 0 bps, completed
//     escrow  : 213401 FOO, 195454 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 8. Claims pay the net output of every round; the fees reach protocol_fee; the keeper holds nothing
// [INFO] Claim order #2 by alice
//     paid    : 97580 BAR to alice, 394730 BAR claimed in total, execution fee 592 BAR at 15 bps, completed
//     escrow  : 213401 FOO, 97874 BAR, pending execution fee 0 FOO / 146 BAR
// [INFO] Claim order #3 by bob
//     paid    : 213080 FOO to bob, 283296 FOO claimed in total, execution fee 425 FOO at 15 bps, completed
//     escrow  : 321 FOO, 97874 BAR, pending execution fee 320 FOO / 146 BAR
// [INFO] Claim order #4 by dave
//     paid    : 87954 BAR to dave, 176794 BAR claimed in total, execution fee 19643 BAR at 1000 bps, completed
//     escrow  : 321 FOO, 9920 BAR, pending execution fee 320 FOO / 9918 BAR
// [INFO] CollectPendingExecutionFee FOO by carol
//     fee     : forwarded 320 FOO, pending 0 FOO
//     escrow  : 1 FOO, 9920 BAR, pending execution fee 0 FOO / 9918 BAR
// [INFO] CollectPendingExecutionFee BAR by carol
//     fee     : forwarded 9918 BAR, pending 0 BAR
//     escrow  : 1 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Paid: alice 394730 BAR (fee 592 at 15 bps), dave 176794 BAR (fee 19643 at 10%), bob 283296 FOO (fee 425 at 15 bps), erin 71714 FOO (fee 0 at 0)
//     fees    : 425 FOO, 20235 BAR received by protocol_fee
//
// [SCENARIO] done
