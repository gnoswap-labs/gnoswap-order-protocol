// PKGPATH: gno.land/r/demo/main

// DCA order - the round's single fee on the swap output. CreateOrder escrows
// exactly the order input and a cancel before any round returns all of it.
// Each round swaps the whole input; the execution fee, floor(swapAmountOut *
// rate / 10000) of the router output in the output token, goes to
// protocol_fee next to the router fee, and the executor receives nothing in
// either token. The rate defaults to the router's 15 bps and shares its
// bounds [0, 1000] (checked against the router's own SetSwapFee bound);
// rounds stay exact with the router fee and the execution fee both at 10%,
// at 0, and in both directions.

package main

import (
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"

	dca "gno.land/r/gnoswap/order/dca"
	router "gno.land/r/gnoswap/router"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	fooBar = h.FooBar(h.Minute)
	barFoo = h.BarFoo(h.Minute)
)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	println("[SCENARIO] 1. No creation fee: the deposit is the input, and a cancel returns all of it")

	alice, bob, carol := h.User("alice"), h.User("bob"), h.User("carol")
	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1001, 3)
	h.Eq(int64(3003), h.Escrow(h.FooPath))

	refund, _ := h.Cancel(0, cur, carolOrder)
	h.Eq(int64(3003), refund)
	h.Eq(int64(3003), h.BalanceOf(h.FooPath, carol.Address()))
	h.Eq(int64(0), h.Escrow(h.FooPath))

	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100_000, 4)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.BarPath, h.FooPath, h.Minute, 0, 70_000, 4)

	println("[SCENARIO] 2. Default 15 bps of the swap output; the input is swapped whole")
	h.Eq(int64(15), h.Config().ExecutionFeeRate())
	h.SkipToNext(fooBar)
	round(cur, fooBar)
	round(cur, barFoo)

	println("[SCENARIO] 3. The fee rounds down on the round's swap output")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 7)
	h.SkipToNext(fooBar)

	r := round(cur, fooBar)
	h.Eq(r.SwapOut*7/h.BPS, r.ExecutionFee)
	round(cur, barFoo)

	println("[SCENARIO] 4. The bound matches the router's swap fee: 1000 bps accepted, 1001 rejected")
	h.Eq(int64(1000), pdca.MaxExecutionFeeRate)
	testing.SetRealm(h.AdminRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-027]", func() { dca.SetExecutionFeeRate(cross(cur), 1001) })
	// The router rejects 1001 too; its message does not format, so only the
	// rejection and the unchanged fee are checked.
	h.Aborts("", func() { router.SetSwapFee(cross(cur), 1001) })
	h.Eq(uint64(15), router.GetSwapFee())
	router.SetSwapFee(cross(cur), 1000)
	h.SetExecutionFeeRate(0, cur, 1000)

	println("[SCENARIO] 5. Router fee and execution fee both at 10%")
	h.SkipToNext(fooBar)

	r = round(cur, fooBar)
	h.Eq(r.SwapOut/10, r.ExecutionFee)
	h.Eq(r.SwapOut-r.SwapOut/10, r.OrderOut)
	round(cur, barFoo)

	println("[SCENARIO] 6. A zero rate: the orders receive the whole router output")
	testing.SetRealm(h.AdminRealm)
	router.SetSwapFee(cross(cur), 15)
	h.SetExecutionFeeRate(0, cur, 0)
	h.SkipToNext(fooBar)

	r = round(cur, fooBar)
	h.Eq(r.SwapOut, r.OrderOut)
	round(cur, barFoo)

	println("[SCENARIO] 7. Claims pay the net output of every round; the keeper holds nothing")
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(h.Escrow(h.FooPath) <= 1 && h.Escrow(h.BarPath) <= 1, "only rounding dust remains")
	h.Eq(int64(0), h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	println("[INFO] alice paid", aliceOrder.Paid, "BAR, bob paid", bobOrder.Paid, "FOO; protocol_fee holds FOO",
		h.BalanceOf(h.FooPath, h.ProtocolFeeAddr), "BAR", h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))

	println("[SCENARIO] done")
}

// round runs a group's round as the keeper and checks that the input left
// the escrow whole, that protocol_fee received the router fee and the
// execution fee in the output token, and that the keeper received nothing.
func round(cur realm, gid string) h.RoundQuote {
	g := h.ModelGroup(gid)
	r := h.Quote(gid)
	escrowIn := h.Escrow(g.InputToken)
	pfOut := h.BalanceOf(g.OutputToken, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)

	in, out := h.Execute(0, cur, gid)

	h.Eq(r.AmountIn, in)
	h.Eq(escrowIn-in, h.Escrow(g.InputToken)) // the whole input was swapped
	h.Eq(pfOut+r.RouterFee+r.ExecutionFee, h.BalanceOf(g.OutputToken, h.ProtocolFeeAddr))
	h.Eq(int64(0), h.BalanceOf(g.InputToken, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(g.OutputToken, h.KeeperAddr))
	h.Eq(r.SwapOut-r.ExecutionFee, out)
	println("[INFO]", h.Label(gid), "round", g.Round, "in", in, "swapOut", r.SwapOut,
		"routerFee", r.RouterFee, "executionFee", r.ExecutionFee, "out", out)

	return r
}

// Output:
// [INFO] keeper granted=keeper
// [SCENARIO] 1. No creation fee: the deposit is the input, and a cancel returns all of it
// [INFO] create order=1 owner=carol group=FOO>BAR:60:0 amountPerExecution=1001 rounds=1-3 deposit=3003 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=3003 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] cancel order=1 owner=carol refund=3003 paid=0 claimedAmount=0
// [INFO] escrow FOO=0 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=2 owner=alice group=FOO>BAR:60:0 amountPerExecution=100000 rounds=1-4 deposit=400000 next=1234567920
// [INFO] log order=2 logs=[1-3 4]
// [INFO] escrow FOO=400000 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=3 owner=bob group=BAR>FOO:60:0 amountPerExecution=70000 rounds=1-4 deposit=280000 next=1234567920
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=400000 BAR=280000 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 2. Default 15 bps of the swap output; the input is swapped whole
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=100000 swapOut=99409 routerFee=149 executionFee=149 orderOut=99260 next=1234567980
// [INFO] escrow FOO=300000 BAR=379260 pendingExecutionFee=FOO:0,BAR:0
// [INFO] FOO>BAR:60:0 round 1 in 100000 swapOut 99409 routerFee 149 executionFee 149 out 99260
// [INFO] round group=BAR>FOO:60:0 round=1 executor=keeper amountIn=70000 swapOut=70217 routerFee=105 executionFee=105 orderOut=70112 next=1234567980
// [INFO] escrow FOO=370112 BAR=309260 pendingExecutionFee=FOO:0,BAR:0
// [INFO] BAR>FOO:60:0 round 1 in 70000 swapOut 70217 routerFee 105 executionFee 105 out 70112
// [SCENARIO] 3. The fee rounds down on the round's swap output
// [INFO] config executionFeeRate=7
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=100000 swapOut=99179 routerFee=148 executionFee=69 orderOut=99110 next=1234568040
// [INFO] escrow FOO=270112 BAR=408370 pendingExecutionFee=FOO:0,BAR:0
// [INFO] FOO>BAR:60:0 round 2 in 100000 swapOut 99179 routerFee 148 executionFee 69 out 99110
// [INFO] round group=BAR>FOO:60:0 round=2 executor=keeper amountIn=70000 swapOut=70380 routerFee=105 executionFee=49 orderOut=70331 next=1234568040
// [INFO] escrow FOO=340443 BAR=338370 pendingExecutionFee=FOO:0,BAR:0
// [INFO] BAR>FOO:60:0 round 2 in 70000 swapOut 70380 routerFee 105 executionFee 49 out 70331
// [SCENARIO] 4. The bound matches the router's swap fee: 1000 bps accepted, 1001 rejected
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-027]"
// [EXPECT] abort contains=""
// [INFO] config executionFeeRate=1000
// [SCENARIO] 5. Router fee and execution fee both at 10%
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=100000 swapOut=89189 routerFee=9909 executionFee=8918 orderOut=80271 next=1234568100
// [INFO] escrow FOO=240443 BAR=418641 pendingExecutionFee=FOO:0,BAR:0
// [INFO] FOO>BAR:60:0 round 3 in 100000 swapOut 89189 routerFee 9909 executionFee 8918 out 80271
// [INFO] round group=BAR>FOO:60:0 round=3 executor=keeper amountIn=70000 swapOut=63583 routerFee=7064 executionFee=6358 orderOut=57225 next=1234568100
// [INFO] escrow FOO=297668 BAR=348641 pendingExecutionFee=FOO:0,BAR:0
// [INFO] BAR>FOO:60:0 round 3 in 70000 swapOut 63583 routerFee 7064 executionFee 6358 out 57225
// [SCENARIO] 6. A zero rate: the orders receive the whole router output
// [INFO] config executionFeeRate=0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=100000 swapOut=98722 routerFee=148 executionFee=0 orderOut=98722 next=1234568160
// [INFO] escrow FOO=197668 BAR=447363 pendingExecutionFee=FOO:0,BAR:0
// [INFO] FOO>BAR:60:0 round 4 in 100000 swapOut 98722 routerFee 148 executionFee 0 out 98722
// [INFO] round group=BAR>FOO:60:0 round=4 executor=keeper amountIn=70000 swapOut=70703 routerFee=106 executionFee=0 orderOut=70703 next=1234568160
// [INFO] escrow FOO=268371 BAR=377363 pendingExecutionFee=FOO:0,BAR:0
// [INFO] BAR>FOO:60:0 round 4 in 70000 swapOut 70703 routerFee 106 executionFee 0 out 70703
// [SCENARIO] 7. Claims pay the net output of every round; the keeper holds nothing
// [INFO] claim order=2 owner=alice paid=377362 claimedAmount=377362 debtX128=1284099748283861013879294319842743475795 status=completed
// [INFO] escrow FOO=268371 BAR=1 pendingExecutionFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=bob paid=268370 claimedAmount=268370 debtX128=1304598844184845376830418668158158095380 status=completed
// [INFO] escrow FOO=1 BAR=1 pendingExecutionFee=FOO:0,BAR:0
// [INFO] alice paid 377362 BAR, bob paid 268370 FOO; protocol_fee holds FOO 13892 BAR 19490
// [SCENARIO] done
