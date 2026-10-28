// PKGPATH: gno.land/r/demo/main

// DCA order - fees on the swap output, without a creation fee. CreateOrder
// escrows exactly the order input and a cancel before any round returns all
// of it. Each round swaps the whole input; the execution fee (to the
// executor) and the protocol fee are each floor(swapAmountOut * rate /
// 10000) of the router output, in the output token, so the executor never
// receives input tokens. Both rates default to the router's 15 bps and share
// its bounds: [0, 1000], checked against the router's own SetSwapFee bound,
// and rounds stay exact at the maximum of every fee at once and in both
// directions.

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

	println("[SCENARIO] 2. Defaults: both fees 15 bps of the swap output; the input is swapped whole")
	h.Eq(int64(15), h.Config().ExecutionFeeRate())
	h.Eq(int64(15), h.Config().ProtocolFeeRate())
	h.SkipToNext(fooBar)
	round(cur, fooBar)
	round(cur, barFoo)

	println("[SCENARIO] 3. Each fee rounds down on its own: 7 + 3 bps differ from 10 bps of the output")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 7)
	h.SetProtocolFeeRate(0, cur, 3)
	h.SkipToNext(fooBar)
	r := round(cur, fooBar)
	h.Eq(r.SwapOut*7/h.BPS+r.SwapOut*3/h.BPS, r.ExecutionFee+r.ProtocolFee)
	h.Ok(r.ExecutionFee+r.ProtocolFee != r.SwapOut*10/h.BPS, "this round shows the separate rounding")
	round(cur, barFoo)

	println("[SCENARIO] 4. Fee bounds match the router's swap fee: 1000 bps accepted, 1001 rejected")
	h.Eq(int64(1000), pdca.MaxProtocolFeeRate)
	testing.SetRealm(h.AdminRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-027]", func() { dca.SetProtocolFeeRate(cross(cur), 1001) })
	h.Aborts("[GNOSWAP-ORDER-DCA-012]", func() { dca.SetExecutionFeeRate(cross(cur), 1001) })
	// The router rejects 1001 too; its message does not format, so only the
	// rejection and the unchanged fee are checked.
	h.Aborts("", func() { router.SetSwapFee(cross(cur), 1001) })
	h.Eq(uint64(15), router.GetSwapFee())
	router.SetSwapFee(cross(cur), 1000)
	h.SetExecutionFeeRate(0, cur, 1000)
	h.SetProtocolFeeRate(0, cur, 1000)

	println("[SCENARIO] 5. Every fee at its maximum: router 10%, then execution and protocol 10% each")
	h.SkipToNext(fooBar)
	r = round(cur, fooBar)
	h.Eq(r.SwapOut/10, r.ExecutionFee)
	h.Eq(r.SwapOut/10, r.ProtocolFee)
	h.Eq(r.SwapOut-2*(r.SwapOut/10), r.OrderOut)
	round(cur, barFoo)

	println("[SCENARIO] 6. Zero rates: the orders receive the whole router output")
	testing.SetRealm(h.AdminRealm)
	router.SetSwapFee(cross(cur), 15)
	h.SetExecutionFeeRate(0, cur, 0)
	h.SetProtocolFeeRate(0, cur, 0)
	h.SkipToNext(fooBar)
	r = round(cur, fooBar)
	h.Eq(r.SwapOut, r.OrderOut)
	round(cur, barFoo)

	println("[SCENARIO] 7. Claims pay the net output of every round")
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(h.Escrow(h.FooPath) <= 1 && h.Escrow(h.BarPath) <= 1, "only rounding dust remains")
	println("[INFO] alice paid", aliceOrder.Paid, "BAR, bob paid", bobOrder.Paid, "FOO; keeper fees FOO",
		h.BalanceOf(h.FooPath, h.KeeperAddr), "BAR", h.BalanceOf(h.BarPath, h.KeeperAddr))

	println("[SCENARIO] done")
}

// round runs a group's round as the keeper and checks that the input left
// the escrow whole and that the keeper was paid in the output token only.
func round(cur realm, gid string) h.RoundQuote {
	g := h.ModelGroup(gid)
	r := h.Quote(gid)
	keeperIn := h.BalanceOf(g.InputToken, h.KeeperAddr)
	keeperOut := h.BalanceOf(g.OutputToken, h.KeeperAddr)
	escrowIn := h.Escrow(g.InputToken)

	testing.SetRealm(h.KeeperRealm)
	in, out := h.Execute(0, cur, gid)

	h.Eq(r.AmountIn, in)
	h.Eq(escrowIn-in, h.Escrow(g.InputToken)) // the whole input was swapped
	h.Eq(keeperIn, h.BalanceOf(g.InputToken, h.KeeperAddr))
	h.Eq(keeperOut+r.ExecutionFee, h.BalanceOf(g.OutputToken, h.KeeperAddr))
	h.Eq(r.SwapOut-r.ExecutionFee-r.ProtocolFee, out)
	println("[INFO]", gid[len("gno.land/r/onbloc/"):len("gno.land/r/onbloc/")+3], "round", g.Round, "in", in, "swapOut", r.SwapOut,
		"routerFee", r.RouterFee, "executionFee", r.ExecutionFee, "protocolFee", r.ProtocolFee, "out", out)

	return r
}

// Output:
// [INFO] keeper granted=keeper
// [SCENARIO] 1. No creation fee: the deposit is the input, and a cancel returns all of it
// [INFO] create order=1 owner=carol group=FOO>BAR:60:0 amountPerExecution=1001 rounds=1-3 deposit=3003 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=3003 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=1 owner=carol refund=3003 paid=0 claimedAmount=0
// [INFO] escrow FOO=0 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=alice group=FOO>BAR:60:0 amountPerExecution=100000 rounds=1-4 deposit=400000 next=1234567920
// [INFO] log order=2 logs=[1-3 4]
// [INFO] escrow FOO=400000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=bob group=BAR>FOO:60:0 amountPerExecution=70000 rounds=1-4 deposit=280000 next=1234567920
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=400000 BAR=280000 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. Defaults: both fees 15 bps of the swap output; the input is swapped whole
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=100000 swapOut=99409 routerFee=149 executionFee=149 protocolFee=149 orderOut=99111 next=1234567980
// [INFO] escrow FOO=300000 BAR=379111 pendingProtocolFee=FOO:0,BAR:0
// [INFO] foo round 1 in 100000 swapOut 99409 routerFee 149 executionFee 149 protocolFee 149 out 99111
// [INFO] round group=BAR>FOO:60:0 round=1 executor=keeper amountIn=70000 swapOut=70217 routerFee=105 executionFee=105 protocolFee=105 orderOut=70007 next=1234567980
// [INFO] escrow FOO=370007 BAR=309111 pendingProtocolFee=FOO:0,BAR:0
// [INFO] bar round 1 in 70000 swapOut 70217 routerFee 105 executionFee 105 protocolFee 105 out 70007
// [SCENARIO] 3. Each fee rounds down on its own: 7 + 3 bps differ from 10 bps of the output
// [INFO] config executionFeeRate=7
// [INFO] config protocolFeeRate=3
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=100000 swapOut=99179 routerFee=148 executionFee=69 protocolFee=29 orderOut=99081 next=1234568040
// [INFO] escrow FOO=270007 BAR=408192 pendingProtocolFee=FOO:0,BAR:0
// [INFO] foo round 2 in 100000 swapOut 99179 routerFee 148 executionFee 69 protocolFee 29 out 99081
// [INFO] round group=BAR>FOO:60:0 round=2 executor=keeper amountIn=70000 swapOut=70380 routerFee=105 executionFee=49 protocolFee=21 orderOut=70310 next=1234568040
// [INFO] escrow FOO=340317 BAR=338192 pendingProtocolFee=FOO:0,BAR:0
// [INFO] bar round 2 in 70000 swapOut 70380 routerFee 105 executionFee 49 protocolFee 21 out 70310
// [SCENARIO] 4. Fee bounds match the router's swap fee: 1000 bps accepted, 1001 rejected
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-027]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [EXPECT] abort contains=""
// [INFO] config executionFeeRate=1000
// [INFO] config protocolFeeRate=1000
// [SCENARIO] 5. Every fee at its maximum: router 10%, then execution and protocol 10% each
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=100000 swapOut=89189 routerFee=9909 executionFee=8918 protocolFee=8918 orderOut=71353 next=1234568100
// [INFO] escrow FOO=240317 BAR=409545 pendingProtocolFee=FOO:0,BAR:0
// [INFO] foo round 3 in 100000 swapOut 89189 routerFee 9909 executionFee 8918 protocolFee 8918 out 71353
// [INFO] round group=BAR>FOO:60:0 round=3 executor=keeper amountIn=70000 swapOut=63583 routerFee=7064 executionFee=6358 protocolFee=6358 orderOut=50867 next=1234568100
// [INFO] escrow FOO=291184 BAR=339545 pendingProtocolFee=FOO:0,BAR:0
// [INFO] bar round 3 in 70000 swapOut 63583 routerFee 7064 executionFee 6358 protocolFee 6358 out 50867
// [SCENARIO] 6. Zero rates: the orders receive the whole router output
// [INFO] config executionFeeRate=0
// [INFO] config protocolFeeRate=0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=100000 swapOut=98722 routerFee=148 executionFee=0 protocolFee=0 orderOut=98722 next=1234568160
// [INFO] escrow FOO=191184 BAR=438267 pendingProtocolFee=FOO:0,BAR:0
// [INFO] foo round 4 in 100000 swapOut 98722 routerFee 148 executionFee 0 protocolFee 0 out 98722
// [INFO] round group=BAR>FOO:60:0 round=4 executor=keeper amountIn=70000 swapOut=70703 routerFee=106 executionFee=0 protocolFee=0 orderOut=70703 next=1234568160
// [INFO] escrow FOO=261887 BAR=368267 pendingProtocolFee=FOO:0,BAR:0
// [INFO] bar round 4 in 70000 swapOut 70703 routerFee 106 executionFee 0 protocolFee 0 out 70703
// [SCENARIO] 7. Claims pay the net output of every round
// [INFO] claim order=2 owner=alice paid=368266 claimedAmount=368266 debtX128=1253147664188732451242665765550749839281 status=completed
// [INFO] escrow FOO=261887 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=bob paid=261886 claimedAmount=261886 debtX128=1273078974654625876871896940235478308478 status=completed
// [INFO] escrow FOO=1 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [INFO] alice paid 368266 BAR, bob paid 261886 FOO; keeper fees FOO 6512 BAR 9136
// [SCENARIO] done
