// PKGPATH: gno.land/r/demo/main

// DCA order - several groups of one pair run in parallel: FOO -> BAR and
// BAR -> FOO (reverse direction) at 60s, FOO -> BAR at 120s, and BAR -> FOO
// at 180s. Rounds interleave on one pool and move its price both ways; each
// group keeps its own round, schedule, accumulator, and orders, and the
// escrow of each token always equals what the model owes in that token
// (input of unexecuted rounds of the groups selling it, plus output credited
// and unpaid to the groups buying it). Rounds credit their whole swap
// output; each payout charges the order's 1% execution fee in that order's
// output token and holds it pending, and the next round of that output
// token, or CollectPendingExecutionFee once every group is idle, forwards
// it to protocol_fee. The keeper earns no tokens.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	fooBar60  = h.FooBar(h.Minute)
	barFoo60  = h.BarFoo(h.Minute)
	fooBar120 = h.FooBar(120)
	barFoo180 = h.BarFoo(180)
	owners    = map[uint64]runtime.Realm{}

	groups []*h.Group
)

func main(cur realm) {
	setup(cur)
	createOrdersInFourGroups(cur)
	interleaveRounds(cur)
	payOwnersPerGroup(cur)
	checkEscrowAndFees(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)

	for _, interval := range []int64{120, 180} {
		dca.AddAllowedInterval(cross(cur), interval)
		h.Info(ufmt.Sprintf("AddAllowedInterval %ds by admin", interval))
		h.Detail("allowed", "intervals "+h.JoinInt64s(h.Config().AllowedIntervals()))
	}

	println()
}

func createOrdersInFourGroups(cur realm) {
	println("[SCENARIO] 1. Orders in four groups, both directions")
	create(cur, "alice", h.FooPath, h.BarPath, h.Minute, 1000, 4)
	create(cur, "bob", h.FooPath, h.BarPath, h.Minute, 2500, 2)
	create(cur, "carol", h.BarPath, h.FooPath, h.Minute, 1500, 5)
	create(cur, "dave", h.BarPath, h.FooPath, h.Minute, 700, 3)
	create(cur, "erin", h.FooPath, h.BarPath, 120, 4000, 3)
	create(cur, "frank", h.BarPath, h.FooPath, 180, 3000, 2)
	h.Eq(barFoo180+","+barFoo60+","+fooBar120+","+fooBar60, h.GroupIDs(10))

	// The same address may hold orders in both directions.
	create(cur, "alice", h.BarPath, h.FooPath, h.Minute, 800, 2)
	println()
}

func interleaveRounds(cur realm) {
	println("[SCENARIO] 2. Rounds interleave until every group is idle; each group's input is its own")

	groups = []*h.Group{h.ModelGroup(fooBar60), h.ModelGroup(barFoo60), h.ModelGroup(fooBar120), h.ModelGroup(barFoo180)}
	testing.SetRealm(h.KeeperRealm)

	for step := 0; ; step++ {
		next := int64(0)

		for _, g := range groups {
			if g.OrderAmount() > 0 && (next == 0 || g.Next < next) {
				next = g.Next
			}
		}

		if next == 0 {
			break
		}

		h.SkipTo(next)

		for _, g := range groups {
			if g.OrderAmount() == 0 || g.Next != next {
				continue
			}

			want := g.OrderAmount()
			in, out := h.Execute(0, cur, g.ID)
			h.Eq(want, in)
			h.Info(ufmt.Sprintf("At %d, %s round %d sold %s for %s", next, h.Label(g.ID), g.Round, h.Amount(in, g.InputToken), h.Amount(out, g.OutputToken)))
		}

		// Mid-run, a reverse-direction order is claimed while others run.
		if step == 2 {
			o := h.OrderOf(3)
			testing.SetRealm(owners[o.ID])
			h.Claim(0, cur, o)
			testing.SetRealm(h.KeeperRealm)
		}
	}

	h.Eq(uint64(4), h.ModelGroup(fooBar60).Round)
	h.Eq(uint64(5), h.ModelGroup(barFoo60).Round)
	h.Eq(uint64(3), h.ModelGroup(fooBar120).Round)
	h.Eq(uint64(2), h.ModelGroup(barFoo180).Round)
	println()
}

func payOwnersPerGroup(cur realm) {
	println("[SCENARIO] 3. Keeper pages per group pay each group's owners in its output token, net of their fees")

	for _, g := range groups {
		h.ClaimGroupAll(0, cur, g.ID, 0, 50)
		h.Info(ufmt.Sprintf("%s paid out: orders were credited %s in total; pending execution fee %s",
			h.Label(g.ID), h.Amount(g.TotalOut, g.OutputToken), h.Amount(dca.GetPendingExecutionFeeAmount(g.OutputToken), g.OutputToken)))
	}

	for _, o := range h.Orders() {
		h.Ok(!h.OrderExists(o.ID), "settled")
	}

	println()
}

func checkEscrowAndFees(cur realm) {
	println("[SCENARIO] 4. Escrow: only rounding dust in both tokens; each order's fee reached protocol_fee in its output token")

	// Every group is idle: the last payouts' fees wait for a collector.
	feeIn := map[string]int64{}

	for _, o := range h.Orders() {
		h.Eq(int64(100), o.Rate)
		h.Eq((o.Paid+o.Fee)*o.Rate/h.BPS, o.Fee)
		feeIn[h.ModelGroup(o.GroupID).OutputToken] += o.Fee
	}

	for _, token := range []string{h.FooPath, h.BarPath} {
		pf := h.BalanceOf(token, h.ProtocolFeeAddr)
		pending := dca.GetPendingExecutionFeeAmount(token)
		h.Ok(pending > 0, "the last payouts left a fee pending")
		h.Eq(pf, h.TotalForwarded(token))

		forwarded, left := h.CollectPending(0, cur, token)
		h.Eq(pending, forwarded)
		h.Eq(int64(0), left)
		h.Eq(pf+pending, h.BalanceOf(token, h.ProtocolFeeAddr))
		h.Eq(feeIn[token], h.BalanceOf(token, h.ProtocolFeeAddr))
		h.Eq(feeIn[token], h.TotalCharged(token))
	}

	h.Ok(feeIn[h.FooPath] > 0, "fees of BAR -> FOO orders are in FOO")
	h.Ok(feeIn[h.BarPath] > 0, "fees of FOO -> BAR orders are in BAR")
	h.Eq(int64(0), h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	h.Ok(h.Escrow(h.FooPath) <= 8 && h.Escrow(h.BarPath) <= 8, "dust bounded")
	h.Info("Final balances")
	h.Detail("dust", h.Amount(h.Escrow(h.FooPath), h.FooPath)+", "+h.Amount(h.Escrow(h.BarPath), h.BarPath))
	h.Detail("fees", "protocol_fee holds "+h.Amount(h.BalanceOf(h.FooPath, h.ProtocolFeeAddr), h.FooPath)+", "+
		h.Amount(h.BalanceOf(h.BarPath, h.ProtocolFeeAddr), h.BarPath))
	println()
}

func create(cur realm, name string, in string, out string, interval int64, ape int64, count int64) {
	user := h.User(name)
	testing.SetRealm(user)

	o := h.Create(0, cur, in, out, interval, 0, ape, count)
	owners[o.ID] = user
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] AddAllowedInterval 120s by admin
//     allowed : intervals [60 120 3600 86400 604800 2592000]
// [INFO] AddAllowedInterval 180s by admin
//     allowed : intervals [60 120 180 3600 86400 604800 2592000]
//
// [SCENARIO] 1. Orders in four groups, both directions
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds, execution fee 100 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 4000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 2 rounds, execution fee 100 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 5000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 9000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : BAR -> FOO, interval 60s, slot offset 0, 1500 BAR per round, 5 rounds, execution fee 100 bps
//     order   : #3 in BAR>FOO:60:0, rounds 1-5, deposit 7500 BAR, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 9000 FOO, 7500 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by dave
//     input   : BAR -> FOO, interval 60s, slot offset 0, 700 BAR per round, 3 rounds, execution fee 100 bps
//     order   : #4 in BAR>FOO:60:0, rounds 1-3, deposit 2100 BAR, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 9000 FOO, 9600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by erin
//     input   : FOO -> BAR, interval 120s, slot offset 0, 4000 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #5 in FOO>BAR:120:0, rounds 1-3, deposit 12000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 21000 FOO, 9600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by frank
//     input   : BAR -> FOO, interval 180s, slot offset 0, 3000 BAR per round, 2 rounds, execution fee 100 bps
//     order   : #6 in BAR>FOO:180:0, rounds 1-2, deposit 6000 BAR, next round at 1234567980
//     logs    : rounds 1-2
//     escrow  : 21000 FOO, 15600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by alice
//     input   : BAR -> FOO, interval 60s, slot offset 0, 800 BAR per round, 2 rounds, execution fee 100 bps
//     order   : #7 in BAR>FOO:60:0, rounds 1-2, deposit 1600 BAR, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 21000 FOO, 17200 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Rounds interleave until every group is idle; each group's input is its own
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3497
//     round   : 1, sold 3500 FOO, swap out 3497 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3497 BAR before their execution fees, next round at 1234567980
//     escrow  : 17500 FOO, 20697 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567920, FOO>BAR:60:0 round 1 sold 3500 FOO for 3497 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2998
//     round   : 1, sold 3000 BAR, swap out 2998 FOO, max order fee rate 100 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 2998 FOO before their execution fees, next round at 1234567980
//     escrow  : 20498 FOO, 17697 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567920, BAR>FOO:60:0 round 1 sold 3000 BAR for 2998 FOO
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3997
//     round   : 1, sold 4000 FOO, swap out 3997 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3997 BAR before their execution fees, next round at 1234568040
//     escrow  : 16498 FOO, 21694 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567920, FOO>BAR:120:0 round 1 sold 4000 FOO for 3997 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3496
//     round   : 2, sold 3500 FOO, swap out 3496 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3496 BAR before their execution fees, next round at 1234568040
//     escrow  : 12998 FOO, 25190 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980, FOO>BAR:60:0 round 2 sold 3500 FOO for 3496 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2999
//     round   : 2, sold 3000 BAR, swap out 2999 FOO, max order fee rate 100 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 2999 FOO before their execution fees, next round at 1234568040
//     escrow  : 15997 FOO, 22190 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980, BAR>FOO:60:0 round 2 sold 3000 BAR for 2999 FOO
// [INFO] ExecuteGroup BAR>FOO:180:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2998
//     round   : 1, sold 3000 BAR, swap out 2998 FOO, max order fee rate 100 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 2998 FOO before their execution fees, next round at 1234568160
//     escrow  : 18995 FOO, 19190 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980, BAR>FOO:180:0 round 1 sold 3000 BAR for 2998 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 3, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568100
//     escrow  : 17995 FOO, 20188 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568040, FOO>BAR:60:0 round 3 sold 1000 FOO for 998 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 2200, amountOutMin 2198
//     round   : 3, sold 2200 BAR, swap out 2198 FOO, max order fee rate 100 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 2198 FOO before their execution fees, next round at 1234568100
//     escrow  : 20193 FOO, 17988 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568040, BAR>FOO:60:0 round 3 sold 2200 BAR for 2198 FOO
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3997
//     round   : 2, sold 4000 FOO, swap out 3997 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3997 BAR before their execution fees, next round at 1234568160
//     escrow  : 16193 FOO, 21985 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568040, FOO>BAR:120:0 round 2 sold 4000 FOO for 3997 BAR
// [INFO] Claim order #3 by carol
//     paid    : 4453 FOO to carol, 4453 FOO claimed in total, execution fee 44 FOO at 100 bps, active
//     logs    : rounds 4-5
//     escrow  : 11740 FOO, 21985 BAR, pending execution fee 44 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 4, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234568160
//     escrow  : 10740 FOO, 22983 BAR, pending execution fee 44 FOO / 0 BAR
// [INFO] At 1234568100, FOO>BAR:60:0 round 4 sold 1000 FOO for 998 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1499
//     round   : 4, sold 1500 BAR, swap out 1499 FOO, max order fee rate 100 bps, pending execution fee forwarded 44 FOO
//     orders  : receive 1499 FOO before their execution fees, next round at 1234568160
//     escrow  : 12195 FOO, 21483 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568100, BAR>FOO:60:0 round 4 sold 1500 BAR for 1499 FOO
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1499
//     round   : 5, sold 1500 BAR, swap out 1499 FOO, max order fee rate 100 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 1499 FOO before their execution fees, next round at 1234568220
//     escrow  : 13694 FOO, 19983 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568160, BAR>FOO:60:0 round 5 sold 1500 BAR for 1499 FOO
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3996
//     round   : 3, sold 4000 FOO, swap out 3996 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3996 BAR before their execution fees, next round at 1234568280
//     escrow  : 9694 FOO, 23979 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568160, FOO>BAR:120:0 round 3 sold 4000 FOO for 3996 BAR
// [INFO] ExecuteGroup BAR>FOO:180:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2999
//     round   : 2, sold 3000 BAR, swap out 2999 FOO, max order fee rate 100 bps, pending execution fee forwarded 0 FOO
//     orders  : receive 2999 FOO before their execution fees, next round at 1234568340
//     escrow  : 12693 FOO, 20979 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568160, BAR>FOO:180:0 round 2 sold 3000 BAR for 2999 FOO
//
// [SCENARIO] 3. Keeper pages per group pay each group's owners in its output token, net of their fees
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 3954 BAR to alice, 3954 BAR claimed in total, execution fee 39 BAR at 100 bps, completed
//     order #2: 4945 BAR to bob, 4945 BAR claimed in total, execution fee 49 BAR at 100 bps, completed
//     escrow  : 12693 FOO, 12080 BAR, pending execution fee 0 FOO / 88 BAR
// [INFO] FOO>BAR:60:0 paid out: orders were credited 8989 BAR in total; pending execution fee 88 BAR
// [INFO] ClaimGroupOrders BAR>FOO:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 3, claimed 3, next cursor 0
//     order #3: 2967 FOO to carol, 7420 FOO claimed in total, execution fee 74 FOO at 100 bps, completed
//     order #4: 2078 FOO to dave, 2078 FOO claimed in total, execution fee 20 FOO at 100 bps, completed
//     order #7: 1584 FOO to alice, 1584 FOO claimed in total, execution fee 15 FOO at 100 bps, completed
//     escrow  : 6064 FOO, 12080 BAR, pending execution fee 65 FOO / 88 BAR
// [INFO] BAR>FOO:60:0 paid out: orders were credited 11193 FOO in total; pending execution fee 65 FOO
// [INFO] ClaimGroupOrders FOO>BAR:120:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 1, claimed 1, next cursor 0
//     order #5: 11870 BAR to erin, 11870 BAR claimed in total, execution fee 119 BAR at 100 bps, completed
//     escrow  : 6064 FOO, 210 BAR, pending execution fee 65 FOO / 207 BAR
// [INFO] FOO>BAR:120:0 paid out: orders were credited 11990 BAR in total; pending execution fee 207 BAR
// [INFO] ClaimGroupOrders BAR>FOO:180:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 1, claimed 1, next cursor 0
//     order #6: 5937 FOO to frank, 5937 FOO claimed in total, execution fee 59 FOO at 100 bps, completed
//     escrow  : 127 FOO, 210 BAR, pending execution fee 124 FOO / 207 BAR
// [INFO] BAR>FOO:180:0 paid out: orders were credited 5997 FOO in total; pending execution fee 124 FOO
//
// [SCENARIO] 4. Escrow: only rounding dust in both tokens; each order's fee reached protocol_fee in its output token
// [INFO] CollectPendingExecutionFee FOO by keeper
//     fee     : forwarded 124 FOO, pending 0 FOO
//     escrow  : 3 FOO, 210 BAR, pending execution fee 0 FOO / 207 BAR
// [INFO] CollectPendingExecutionFee BAR by keeper
//     fee     : forwarded 207 BAR, pending 0 BAR
//     escrow  : 3 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Final balances
//     dust    : 3 FOO, 3 BAR
//     fees    : protocol_fee holds 168 FOO, 207 BAR
//
// [SCENARIO] done
