// PKGPATH: gno.land/r/demo/main

// DCA order - several groups of one pair run in parallel: FOO -> BAR and
// BAR -> FOO (reverse direction) at 60s, FOO -> BAR at 120s, and BAR -> FOO
// at 180s. Rounds interleave on one pool and move its price both ways; each
// group keeps its own round, schedule, accumulator, and orders, and the
// escrow of each token always equals what the model owes in that token
// (input of unexecuted rounds of the groups selling it, plus output credited
// and unpaid to the groups buying it). Each round's execution fee goes to
// protocol_fee in that round's output token; the keeper earns no tokens.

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
	checkEscrowAndFees()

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
	println("[SCENARIO] 3. Keeper pages per group pay each group's owners in its output token")

	for _, g := range groups {
		h.ClaimGroupAll(0, cur, g.ID, 0, 50)
		h.Info(ufmt.Sprintf("%s paid out: orders received %s in total", h.Label(g.ID), h.Amount(g.TotalOut, g.OutputToken)))
	}

	for _, o := range h.Orders() {
		h.Ok(!h.OrderExists(o.ID), "settled")
	}

	println()
}

func checkEscrowAndFees() {
	println("[SCENARIO] 4. Escrow: only rounding dust in both tokens; fees went to protocol_fee in both")
	h.Ok(h.BalanceOf(h.FooPath, h.ProtocolFeeAddr) > 0, "fees of BAR -> FOO rounds are in FOO")
	h.Ok(h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) > 0, "fees of FOO -> BAR rounds are in BAR")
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
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 4000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 5000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 9000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : BAR -> FOO, interval 60s, slot offset 0, 1500 BAR per round, 5 rounds
//     order   : #3 in BAR>FOO:60:0, rounds 1-5, deposit 7500 BAR, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 9000 FOO, 7500 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by dave
//     input   : BAR -> FOO, interval 60s, slot offset 0, 700 BAR per round, 3 rounds
//     order   : #4 in BAR>FOO:60:0, rounds 1-3, deposit 2100 BAR, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 9000 FOO, 9600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by erin
//     input   : FOO -> BAR, interval 120s, slot offset 0, 4000 FOO per round, 3 rounds
//     order   : #5 in FOO>BAR:120:0, rounds 1-3, deposit 12000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 21000 FOO, 9600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by frank
//     input   : BAR -> FOO, interval 180s, slot offset 0, 3000 BAR per round, 2 rounds
//     order   : #6 in BAR>FOO:180:0, rounds 1-2, deposit 6000 BAR, next round at 1234567980
//     logs    : rounds 1-2
//     escrow  : 21000 FOO, 15600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by alice
//     input   : BAR -> FOO, interval 60s, slot offset 0, 800 BAR per round, 2 rounds
//     order   : #7 in BAR>FOO:60:0, rounds 1-2, deposit 1600 BAR, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 21000 FOO, 17200 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Rounds interleave until every group is idle; each group's input is its own
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3492
//     round   : 1, sold 3500 FOO, swap out 3492 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3458 BAR, next round at 1234567980
//     escrow  : 17500 FOO, 20658 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567920, FOO>BAR:60:0 round 1 sold 3500 FOO for 3458 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2994
//     round   : 1, sold 3000 BAR, swap out 2994 FOO, router fee 4 FOO, execution fee 29 FOO
//     orders  : receive 2965 FOO, next round at 1234567980
//     escrow  : 20465 FOO, 17658 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567920, BAR>FOO:60:0 round 1 sold 3000 BAR for 2965 FOO
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3992
//     round   : 1, sold 4000 FOO, swap out 3992 BAR, router fee 5 BAR, execution fee 39 BAR
//     orders  : receive 3953 BAR, next round at 1234568040
//     escrow  : 16465 FOO, 21611 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567920, FOO>BAR:120:0 round 1 sold 4000 FOO for 3953 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3491
//     round   : 2, sold 3500 FOO, swap out 3491 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3457 BAR, next round at 1234568040
//     escrow  : 12965 FOO, 25068 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980, FOO>BAR:60:0 round 2 sold 3500 FOO for 3457 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2995
//     round   : 2, sold 3000 BAR, swap out 2995 FOO, router fee 4 FOO, execution fee 29 FOO
//     orders  : receive 2966 FOO, next round at 1234568040
//     escrow  : 15931 FOO, 22068 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980, BAR>FOO:60:0 round 2 sold 3000 BAR for 2966 FOO
// [INFO] ExecuteGroup BAR>FOO:180:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2994
//     round   : 1, sold 3000 BAR, swap out 2994 FOO, router fee 4 FOO, execution fee 29 FOO
//     orders  : receive 2965 FOO, next round at 1234568160
//     escrow  : 18896 FOO, 19068 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234567980, BAR>FOO:180:0 round 1 sold 3000 BAR for 2965 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 3, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234568100
//     escrow  : 17896 FOO, 20056 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568040, FOO>BAR:60:0 round 3 sold 1000 FOO for 988 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 2200, amountOutMin 2195
//     round   : 3, sold 2200 BAR, swap out 2195 FOO, router fee 3 FOO, execution fee 21 FOO
//     orders  : receive 2174 FOO, next round at 1234568100
//     escrow  : 20070 FOO, 17856 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568040, BAR>FOO:60:0 round 3 sold 2200 BAR for 2174 FOO
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3992
//     round   : 2, sold 4000 FOO, swap out 3992 BAR, router fee 5 BAR, execution fee 39 BAR
//     orders  : receive 3953 BAR, next round at 1234568160
//     escrow  : 16070 FOO, 21809 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568040, FOO>BAR:120:0 round 2 sold 4000 FOO for 3953 BAR
// [INFO] Claim order #3 by carol
//     paid    : 4447 FOO to carol, 4447 FOO claimed in total, active
//     logs    : rounds 4-5
//     escrow  : 11623 FOO, 21809 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 4, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234568160
//     escrow  : 10623 FOO, 22797 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568100, FOO>BAR:60:0 round 4 sold 1000 FOO for 988 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1497
//     round   : 4, sold 1500 BAR, swap out 1497 FOO, router fee 2 FOO, execution fee 14 FOO
//     orders  : receive 1483 FOO, next round at 1234568160
//     escrow  : 12106 FOO, 21297 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568100, BAR>FOO:60:0 round 4 sold 1500 BAR for 1483 FOO
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1497
//     round   : 5, sold 1500 BAR, swap out 1497 FOO, router fee 2 FOO, execution fee 14 FOO
//     orders  : receive 1483 FOO, next round at 1234568220
//     escrow  : 13589 FOO, 19797 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568160, BAR>FOO:60:0 round 5 sold 1500 BAR for 1483 FOO
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3991
//     round   : 3, sold 4000 FOO, swap out 3991 BAR, router fee 5 BAR, execution fee 39 BAR
//     orders  : receive 3952 BAR, next round at 1234568280
//     escrow  : 9589 FOO, 23749 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568160, FOO>BAR:120:0 round 3 sold 4000 FOO for 3952 BAR
// [INFO] ExecuteGroup BAR>FOO:180:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2995
//     round   : 2, sold 3000 BAR, swap out 2995 FOO, router fee 4 FOO, execution fee 29 FOO
//     orders  : receive 2966 FOO, next round at 1234568340
//     escrow  : 12555 FOO, 20749 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] At 1234568160, BAR>FOO:180:0 round 2 sold 3000 BAR for 2966 FOO
//
// [SCENARIO] 3. Keeper pages per group pay each group's owners in its output token
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 3951 BAR to alice, 3951 BAR claimed in total, completed
//     order #2: 4939 BAR to bob, 4939 BAR claimed in total, completed
//     escrow  : 12555 FOO, 11859 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] FOO>BAR:60:0 paid out: orders received 8891 BAR in total
// [INFO] ClaimGroupOrders BAR>FOO:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 3, claimed 3, next cursor 0
//     order #3: 2965 FOO to carol, 7412 FOO claimed in total, completed
//     order #4: 2075 FOO to dave, 2075 FOO claimed in total, completed
//     order #7: 1581 FOO to alice, 1581 FOO claimed in total, completed
//     escrow  : 5934 FOO, 11859 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR>FOO:60:0 paid out: orders received 11071 FOO in total
// [INFO] ClaimGroupOrders FOO>BAR:120:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 1, claimed 1, next cursor 0
//     order #5: 11857 BAR to erin, 11857 BAR claimed in total, completed
//     escrow  : 5934 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] FOO>BAR:120:0 paid out: orders received 11858 BAR in total
// [INFO] ClaimGroupOrders BAR>FOO:180:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 1, claimed 1, next cursor 0
//     order #6: 5930 FOO to frank, 5930 FOO claimed in total, completed
//     escrow  : 4 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR>FOO:180:0 paid out: orders received 5931 FOO in total
//
// [SCENARIO] 4. Escrow: only rounding dust in both tokens; fees went to protocol_fee in both
// [INFO] Final balances
//     dust    : 4 FOO, 2 BAR
//     fees    : protocol_fee holds 188 FOO, 230 BAR
//
// [SCENARIO] done
