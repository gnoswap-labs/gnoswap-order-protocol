// PKGPATH: gno.land/r/demo/main

// DCA order - accounting when a new order joins one group every round until
// every order ends: deposits (exactly the input), escrow, the keeper's
// execution fee and the protocol fee taken from the swap output (router fee
// included at protocol_fee), per-order claims (Q128
// accumulator), and final dust, all checked exactly by the harness model.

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
	h.SetExecutionFeeRate(0, cur, 30) // 0.3% of the swap output
	h.SetProtocolFeeRate(0, cur, 100) // 1%

	apes := []int64{1000, 2500, 700, 3000, 1234}
	counts := []int64{3, 2, 4, 3, 1}
	orders := []*h.Order{}

	println("[SCENARIO] 1. One order joins per round, each round executes")

	for i := range apes {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i]))

		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		in, out := h.Execute(0, cur, groupID)
		println("[INFO] round", h.ModelGroup(groupID).Round, "in", in, "out", out)
	}

	println("[SCENARIO] 2. Rounds keep running until every order ended")

	g := h.ModelGroup(groupID)
	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		in, out := h.Execute(0, cur, groupID)
		println("[INFO] round", g.Round, "in", in, "out", out)
	}

	h.Eq(uint64(6), g.Round) // user2 (rounds 3-6) and user3 (rounds 4-6) end last
	h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))

	println("[SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted")

	for i, o := range orders {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		paid := h.Claim(0, cur, o)
		println("[INFO] order", o.ID, "ape", o.Ape, "rounds", o.Rounds, "paid", paid, "pro-rata floor", o.FloorSum)
	}

	println("[SCENARIO] 4. Escrow keeps no FOO and only rounding dust in BAR")
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Ok(dust <= int64(len(orders)), "dust at most one unit per order")
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust,
		"keeper fees", h.BalanceOf(h.BarPath, h.KeeperAddr))

	println("[SCENARIO] done")
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=30
// [INFO] config protocolFeeRate=100
// [SCENARIO] 1. One order joins per round, each round executes
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-3 deposit=3000 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=3000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234567980
// [INFO] escrow FOO=2000 BAR=986 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 1 in 1000 out 986
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=2500 rounds=2-3 deposit=5000 next=1234567980
// [INFO] log order=2 logs=[2-3]
// [INFO] escrow FOO=7000 BAR=986 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=3500 swapOut=3492 routerFee=5 executionFee=10 protocolFee=34 orderOut=3448 next=1234568040
// [INFO] escrow FOO=3500 BAR=4434 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 2 in 3500 out 3448
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=700 rounds=3-6 deposit=2800 next=1234568040
// [INFO] log order=3 logs=[3-5 6]
// [INFO] escrow FOO=6300 BAR=4434 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=4200 swapOut=4188 routerFee=6 executionFee=12 protocolFee=41 orderOut=4135 next=1234568100
// [INFO] escrow FOO=2100 BAR=8569 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 3 in 4200 out 4135
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=3000 rounds=4-6 deposit=9000 next=1234568100
// [INFO] log order=4 logs=[4-6]
// [INFO] escrow FOO=11100 BAR=8569 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=3700 swapOut=3689 routerFee=5 executionFee=11 protocolFee=36 orderOut=3642 next=1234568160
// [INFO] escrow FOO=7400 BAR=12211 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 4 in 3700 out 3642
// [INFO] create order=5 owner=user4 group=FOO>BAR:60:0 amountPerExecution=1234 rounds=5-5 deposit=1234 next=1234568160
// [INFO] log order=5 logs=[5]
// [INFO] escrow FOO=8634 BAR=12211 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=4934 swapOut=4918 routerFee=7 executionFee=14 protocolFee=49 orderOut=4855 next=1234568220
// [INFO] escrow FOO=3700 BAR=17066 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 5 in 4934 out 4855
// [SCENARIO] 2. Rounds keep running until every order ended
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=3700 swapOut=3687 routerFee=5 executionFee=11 protocolFee=36 orderOut=3640 next=1234568280
// [INFO] escrow FOO=0 BAR=20706 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 6 in 3700 out 3640
// [SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted
// [INFO] claim order=1 owner=user0 paid=2955 claimedAmount=2955 debtX128=1005761249162653785176580881365829576992 status=completed
// [INFO] escrow FOO=0 BAR=17751 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 ape 1000 rounds 3 paid 2955 pro-rata floor 2955
// [INFO] claim order=2 owner=user1 paid=4924 claimedAmount=4924 debtX128=1005761249162653785176580881365829576992 status=completed
// [INFO] escrow FOO=0 BAR=12827 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 2 ape 2500 rounds 2 paid 4924 pro-rata floor 4923
// [INFO] claim order=3 owner=user2 paid=2755 claimedAmount=2755 debtX128=2010307721453380100447549002202180318232 status=completed
// [INFO] escrow FOO=0 BAR=10072 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 3 ape 700 rounds 4 paid 2755 pro-rata floor 2754
// [INFO] claim order=4 owner=user3 paid=8856 claimedAmount=8856 debtX128=2010307721453380100447549002202180318232 status=completed
// [INFO] escrow FOO=0 BAR=1216 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 4 ape 3000 rounds 3 paid 8856 pro-rata floor 8854
// [INFO] claim order=5 owner=user4 paid=1214 claimedAmount=1214 debtX128=1675543446968997395851148037053089429124 status=completed
// [INFO] escrow FOO=0 BAR=2 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 5 ape 1234 rounds 1 paid 1214 pro-rata floor 1214
// [SCENARIO] 4. Escrow keeps no FOO and only rounding dust in BAR
// [INFO] total out 20706 paid 20704 dust 2 keeper fees 60
// [SCENARIO] done
