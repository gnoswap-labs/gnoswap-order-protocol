// PKGPATH: gno.land/r/demo/main

// DCA order - the round's single fee on the swap output. CreateOrder escrows
// exactly the order input and a cancel before any round returns all of it.
// Each round swaps the whole input on the pool directly, without the router;
// the execution fee, floor(swapAmountOut * rate / 10000) of the pool output
// in the output token, goes to protocol_fee, and the executor receives
// nothing in either token. The rate defaults to 15 bps and is bounded by
// [0, 1000], the router's own SetSwapFee bound; the router swap fee, even at
// 10%, is never taken from a round, and rounds stay exact with the execution
// fee at 10%, at 0, and in both directions.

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

	alice, bob, carol    runtime.Realm
	aliceOrder, bobOrder *h.Order
)

func main(cur realm) {
	setup(cur)
	depositTheInputWithoutCreationFee(cur)
	takeDefaultFeeOnSwapOutput(cur)
	roundFeeDown(cur)
	boundRateLikeRouterSwapFee(cur)
	takeOnlyTheExecutionFeeAtTenPercent(cur)
	payWholeOutputAtZeroRate(cur)
	claimNetOutput(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob, carol = h.User("alice"), h.User("bob"), h.User("carol")

	println()
}

func depositTheInputWithoutCreationFee(cur realm) {
	println("[SCENARIO] 1. No creation fee: the deposit is the input, and a cancel returns all of it")

	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1001, 3)
	h.Eq(int64(3003), h.Escrow(h.FooPath))

	refund, _ := h.Cancel(0, cur, carolOrder)
	h.Eq(int64(3003), refund)
	h.Eq(int64(3003), h.BalanceOf(h.FooPath, carol.Address()))
	h.Eq(int64(0), h.Escrow(h.FooPath))

	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100_000, 4)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.BarPath, h.FooPath, h.Minute, 0, 70_000, 4)

	println()
}

func takeDefaultFeeOnSwapOutput(cur realm) {
	println("[SCENARIO] 2. Default 15 bps of the swap output; the input is swapped whole")

	h.Eq(int64(15), h.Config().ExecutionFeeRate())
	h.Info("GetConfig: executionFeeRate 15 bps by default")
	h.SkipToNext(fooBar)
	round(cur, fooBar)
	round(cur, barFoo)

	println()
}

func roundFeeDown(cur realm) {
	println("[SCENARIO] 3. The fee rounds down on the round's swap output")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 7)
	h.SkipToNext(fooBar)

	r := round(cur, fooBar)
	h.Eq(r.SwapOut*7/h.BPS, r.ExecutionFee)
	round(cur, barFoo)

	println()
}

func boundRateLikeRouterSwapFee(cur realm) {
	println("[SCENARIO] 4. The bound matches the router's swap fee: 1000 bps accepted, 1001 rejected")

	h.Eq(int64(1000), pdca.MaxExecutionFeeRate)
	testing.SetRealm(h.AdminRealm)
	h.Info("SetExecutionFeeRate 1001 bps by admin")
	h.Aborts("[GNOSWAP-ORDER-DCA-027]", func() { dca.SetExecutionFeeRate(cross(cur), 1001) })
	h.Eq(uint64(15), router.GetSwapFee())
	router.SetSwapFee(cross(cur), 1000)
	h.Info(ufmt.Sprintf("router.SetSwapFee 1000 bps by admin: router swap fee is now %d bps", router.GetSwapFee()))
	h.SetExecutionFeeRate(0, cur, 1000)

	println()
}

func takeOnlyTheExecutionFeeAtTenPercent(cur realm) {
	println("[SCENARIO] 5. Execution fee at 10%; the 10% router fee does not apply to the pool swap")

	h.SkipToNext(fooBar)

	r := round(cur, fooBar)
	h.Eq(r.SwapOut/10, r.ExecutionFee)
	h.Eq(r.SwapOut-r.SwapOut/10, r.OrderOut)
	round(cur, barFoo)

	println()
}

func payWholeOutputAtZeroRate(cur realm) {
	println("[SCENARIO] 6. A zero rate: the orders receive the whole pool output")

	testing.SetRealm(h.AdminRealm)
	router.SetSwapFee(cross(cur), 15)
	h.Info(ufmt.Sprintf("router.SetSwapFee 15 bps by admin: router swap fee is now %d bps", router.GetSwapFee()))
	h.SetExecutionFeeRate(0, cur, 0)
	h.SkipToNext(fooBar)

	r := round(cur, fooBar)
	h.Eq(r.SwapOut, r.OrderOut)
	round(cur, barFoo)

	println()
}

func claimNetOutput(cur realm) {
	println("[SCENARIO] 7. Claims pay the net output of every round; the keeper holds nothing")

	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(h.Escrow(h.FooPath) <= 1 && h.Escrow(h.BarPath) <= 1, "only rounding dust remains")
	h.Eq(int64(0), h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	h.Info(ufmt.Sprintf("Alice was paid %d BAR and bob %d FOO in total; the keeper holds nothing", aliceOrder.Paid, bobOrder.Paid))
	h.Detail("fees", h.Amount(h.BalanceOf(h.FooPath, h.ProtocolFeeAddr), h.FooPath)+", "+
		h.Amount(h.BalanceOf(h.BarPath, h.ProtocolFeeAddr), h.BarPath)+" at protocol_fee")

	println()
}

// round runs a group's round as the keeper and checks that the input left
// the escrow whole, that protocol_fee received only the execution fee in the
// output token, and that the keeper received nothing.
func round(cur realm, gid string) h.RoundQuote {
	g := h.ModelGroup(gid)
	r := h.Quote(gid)
	escrowIn := h.Escrow(g.InputToken)
	pfOut := h.BalanceOf(g.OutputToken, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)

	in, out := h.Execute(0, cur, gid)

	h.Eq(r.AmountIn, in)
	h.Eq(escrowIn-in, h.Escrow(g.InputToken)) // the whole input was swapped
	h.Eq(pfOut+r.ExecutionFee, h.BalanceOf(g.OutputToken, h.ProtocolFeeAddr))
	h.Eq(int64(0), h.BalanceOf(g.InputToken, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(g.OutputToken, h.KeeperAddr))
	h.Eq(r.SwapOut-r.ExecutionFee, out)
	h.Info(ufmt.Sprintf("protocol_fee received %s from round %d of %s (execution fee only); the keeper received nothing",
		h.Amount(r.ExecutionFee, g.OutputToken), g.Round, h.Label(gid)))

	return r
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 1. No creation fee: the deposit is the input, and a cancel returns all of it
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1001 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3003 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3003 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #1 by carol
//     refund  : 3003 FOO
//     paid    : 0 BAR to carol, 0 BAR claimed in total, completed
//     escrow  : 0 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100000 FOO per round, 4 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-4, deposit 400000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 400000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : BAR -> FOO, interval 60s, slot offset 0, 70000 BAR per round, 4 rounds
//     order   : #3 in BAR>FOO:60:0, rounds 1-4, deposit 280000 BAR, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 400000 FOO, 280000 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Default 15 bps of the swap output; the input is swapped whole
// [INFO] GetConfig: executionFeeRate 15 bps by default
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 99558
//     round   : 1, sold 100000 FOO, swap out 99558 BAR, execution fee 149 BAR
//     orders  : receive 99409 BAR, next round at 1234567980
//     escrow  : 300000 FOO, 379409 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 149 BAR from round 1 of FOO>BAR:60:0 (execution fee only); the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 70000, amountOutMin 70322
//     round   : 1, sold 70000 BAR, swap out 70322 FOO, execution fee 105 FOO
//     orders  : receive 70217 FOO, next round at 1234567980
//     escrow  : 370217 FOO, 309409 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 105 FOO from round 1 of BAR>FOO:60:0 (execution fee only); the keeper received nothing
//
// [SCENARIO] 3. The fee rounds down on the round's swap output
// [INFO] SetExecutionFeeRate 7 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 99327
//     round   : 2, sold 100000 FOO, swap out 99327 BAR, execution fee 69 BAR
//     orders  : receive 99258 BAR, next round at 1234568040
//     escrow  : 270217 FOO, 408667 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 69 BAR from round 2 of FOO>BAR:60:0 (execution fee only); the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 70000, amountOutMin 70485
//     round   : 2, sold 70000 BAR, swap out 70485 FOO, execution fee 49 FOO
//     orders  : receive 70436 FOO, next round at 1234568040
//     escrow  : 340653 FOO, 338667 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 49 FOO from round 2 of BAR>FOO:60:0 (execution fee only); the keeper received nothing
//
// [SCENARIO] 4. The bound matches the router's swap fee: 1000 bps accepted, 1001 rejected
// [INFO] SetExecutionFeeRate 1001 bps by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-027]"
// [INFO] router.SetSwapFee 1000 bps by admin: router swap fee is now 1000 bps
// [INFO] SetExecutionFeeRate 1000 bps
//
// [SCENARIO] 5. Execution fee at 10%; the 10% router fee does not apply to the pool swap
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 99098
//     round   : 3, sold 100000 FOO, swap out 99098 BAR, execution fee 9909 BAR
//     orders  : receive 89189 BAR, next round at 1234568100
//     escrow  : 240653 FOO, 427856 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 9909 BAR from round 3 of FOO>BAR:60:0 (execution fee only); the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 70000, amountOutMin 70647
//     round   : 3, sold 70000 BAR, swap out 70647 FOO, execution fee 7064 FOO
//     orders  : receive 63583 FOO, next round at 1234568100
//     escrow  : 304236 FOO, 357856 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 7064 FOO from round 3 of BAR>FOO:60:0 (execution fee only); the keeper received nothing
//
// [SCENARIO] 6. A zero rate: the orders receive the whole pool output
// [INFO] router.SetSwapFee 15 bps by admin: router swap fee is now 15 bps
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 100000, amountOutMin 98870
//     round   : 4, sold 100000 FOO, swap out 98870 BAR, execution fee 0 BAR
//     orders  : receive 98870 BAR, next round at 1234568160
//     escrow  : 204236 FOO, 456726 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 0 BAR from round 4 of FOO>BAR:60:0 (execution fee only); the keeper received nothing
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 70000, amountOutMin 70809
//     round   : 4, sold 70000 BAR, swap out 70809 FOO, execution fee 0 FOO
//     orders  : receive 70809 FOO, next round at 1234568160
//     escrow  : 275045 FOO, 386726 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] protocol_fee received 0 FOO from round 4 of BAR>FOO:60:0 (execution fee only); the keeper received nothing
//
// [SCENARIO] 7. Claims pay the net output of every round; the keeper holds nothing
// [INFO] Claim order #2 by alice
//     paid    : 386725 BAR to alice, 386725 BAR claimed in total, completed
//     escrow  : 275045 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by bob
//     paid    : 275044 FOO to bob, 275044 FOO claimed in total, completed
//     escrow  : 1 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Alice was paid 386725 BAR and bob 275044 FOO in total; the keeper holds nothing
//     fees    : 7218 FOO, 10127 BAR at protocol_fee
//
// [SCENARIO] done
