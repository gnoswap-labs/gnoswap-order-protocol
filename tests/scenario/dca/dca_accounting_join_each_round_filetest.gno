// PKGPATH: gno.land/r/demo/main

// DCA order - accounting when a new order joins one group every round until
// every order ends: deposits (exactly the input), escrow, the whole swap
// output credited to the orders (no fee taken by the round, no router fee on
// the pool swap), nothing to the keeper, per-order claims (Q128 accumulator)
// net of each order's execution fee, the fees pending until collected to
// protocol_fee, and final dust, all checked exactly by the harness model.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	orders []*h.Order
)

func main(cur realm) {
	setup(cur)
	joinOneOrderPerRound(cur)
	runUntilEveryOrderEnded(cur)
	claimEveryOrder(cur)
	checkEscrow(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)
	println()
}

func joinOneOrderPerRound(cur realm) {
	println("[SCENARIO] 1. One order joins per round, each round executes")

	apes := []int64{1000, 2500, 700, 3000, 1234}
	counts := []int64{3, 2, 4, 3, 1}

	for i := range apes {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i]))

		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		in, out := h.Execute(0, cur, groupID)
		h.Info(ufmt.Sprintf("Round %d sold %d FOO; orders received %d BAR", h.ModelGroup(groupID).Round, in, out))
	}

	println()
}

func runUntilEveryOrderEnded(cur realm) {
	println("[SCENARIO] 2. Rounds keep running until every order ended")

	g := h.ModelGroup(groupID)
	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		in, out := h.Execute(0, cur, groupID)
		h.Info(ufmt.Sprintf("Round %d sold %d FOO; orders received %d BAR", g.Round, in, out))
	}

	h.Eq(uint64(6), g.Round) // user2 (rounds 3-6) and user3 (rounds 4-6) end last
	h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))
	h.Info("GetExecutableGroups: none, every order ended after round 6")

	println()
}

func claimEveryOrder(cur realm) {
	println("[SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted")

	for i, o := range orders {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))

		gross := o.OwedGross()
		fee := gross * 100 / h.BPS // its only payout: floor(gross * 100 / 10000)
		paid := h.Claim(0, cur, o)
		h.Eq(gross-fee, paid)
		h.Eq(fee, o.Fee)
		h.Info(ufmt.Sprintf("Order #%d (%d FOO per round, %d rounds): paid %d BAR after a %d BAR execution fee (pro-rata floor %d BAR)",
			o.ID, o.Ape, o.Rounds, paid, fee, o.FloorSum))
	}

	println()
}

func checkEscrow(cur realm) {
	println("[SCENARIO] 4. The pending fees go to protocol_fee; escrow keeps no FOO and only rounding dust in BAR")

	g := h.ModelGroup(groupID)
	h.Eq(int64(0), h.Escrow(h.FooPath))

	// No round ran after the claims: every fee they charged is pending.
	pending := h.PendingExecutionFee(h.BarPath)
	h.Eq(h.TotalCharged(h.BarPath), pending)
	h.Eq(int64(0), h.TotalForwarded(h.BarPath))

	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)
	testing.SetRealm(h.KeeperRealm)
	forwarded, left := h.CollectPending(0, cur, h.BarPath)
	h.Eq(pending, forwarded)
	h.Eq(int64(0), left)
	h.Eq(pfBefore+pending, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath)-h.TotalCharged(h.BarPath), dust)
	h.Ok(dust <= int64(len(orders)), "dust at most one unit per order")
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr)) // the keeper earns no tokens
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow", g.TotalOut, h.TotalPaid(h.BarPath), dust))
	h.Detail("fees", h.Amount(h.BalanceOf(h.BarPath, h.ProtocolFeeAddr), h.BarPath)+" at protocol_fee, keeper earned nothing")

	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
//
// [SCENARIO] 1. One order joins per round, each round executes
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 1, sold 1000 FOO, swap out 998 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234567980
//     escrow  : 2000 FOO, 998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1 sold 1000 FOO; orders received 998 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 2 rounds, execution fee 100 bps
//     order   : #2 in FOO>BAR:60:0, rounds 2-3, deposit 5000 FOO, next round at 1234567980
//     logs    : rounds 2-3
//     escrow  : 7000 FOO, 998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3497
//     round   : 2, sold 3500 FOO, swap out 3497 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3497 BAR before their execution fees, next round at 1234568040
//     escrow  : 3500 FOO, 4495 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2 sold 3500 FOO; orders received 3497 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 700 FOO per round, 4 rounds, execution fee 100 bps
//     order   : #3 in FOO>BAR:60:0, rounds 3-6, deposit 2800 FOO, next round at 1234568040
//     logs    : rounds 3-5, 6
//     escrow  : 6300 FOO, 4495 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4200, amountOutMin 4194
//     round   : 3, sold 4200 FOO, swap out 4194 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 4194 BAR before their execution fees, next round at 1234568100
//     escrow  : 2100 FOO, 8689 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3 sold 4200 FOO; orders received 4194 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #4 in FOO>BAR:60:0, rounds 4-6, deposit 9000 FOO, next round at 1234568100
//     logs    : rounds 4-6
//     escrow  : 11100 FOO, 8689 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3700, amountOutMin 3694
//     round   : 4, sold 3700 FOO, swap out 3694 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3694 BAR before their execution fees, next round at 1234568160
//     escrow  : 7400 FOO, 12383 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4 sold 3700 FOO; orders received 3694 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1234 FOO per round, 1 rounds, execution fee 100 bps
//     order   : #5 in FOO>BAR:60:0, rounds 5, deposit 1234 FOO, next round at 1234568160
//     logs    : rounds 5
//     escrow  : 8634 FOO, 12383 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4934, amountOutMin 4925
//     round   : 5, sold 4934 FOO, swap out 4925 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 4925 BAR before their execution fees, next round at 1234568220
//     escrow  : 3700 FOO, 17308 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5 sold 4934 FOO; orders received 4925 BAR
//
// [SCENARIO] 2. Rounds keep running until every order ended
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3700, amountOutMin 3692
//     round   : 6, sold 3700 FOO, swap out 3692 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3692 BAR before their execution fees, next round at 1234568280
//     escrow  : 0 FOO, 21000 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6 sold 3700 FOO; orders received 3692 BAR
// [INFO] GetExecutableGroups: none, every order ended after round 6
//
// [SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted
// [INFO] Claim order #1 by user0
//     paid    : 2966 BAR to user0, 2966 BAR claimed in total, execution fee 29 BAR at 100 bps, completed
//     escrow  : 0 FOO, 18034 BAR, pending execution fee 0 FOO / 29 BAR
// [INFO] Order #1 (1000 FOO per round, 3 rounds): paid 2966 BAR after a 29 BAR execution fee (pro-rata floor 2995 BAR)
// [INFO] Claim order #2 by user1
//     paid    : 4945 BAR to user1, 4945 BAR claimed in total, execution fee 49 BAR at 100 bps, completed
//     escrow  : 0 FOO, 13089 BAR, pending execution fee 0 FOO / 78 BAR
// [INFO] Order #2 (2500 FOO per round, 2 rounds): paid 4945 BAR after a 49 BAR execution fee (pro-rata floor 4993 BAR)
// [INFO] Claim order #3 by user2
//     paid    : 2768 BAR to user2, 2768 BAR claimed in total, execution fee 27 BAR at 100 bps, completed
//     escrow  : 0 FOO, 10321 BAR, pending execution fee 0 FOO / 105 BAR
// [INFO] Order #3 (700 FOO per round, 4 rounds): paid 2768 BAR after a 27 BAR execution fee (pro-rata floor 2793 BAR)
// [INFO] Claim order #4 by user3
//     paid    : 8894 BAR to user3, 8894 BAR claimed in total, execution fee 89 BAR at 100 bps, completed
//     escrow  : 0 FOO, 1427 BAR, pending execution fee 0 FOO / 194 BAR
// [INFO] Order #4 (3000 FOO per round, 3 rounds): paid 8894 BAR after a 89 BAR execution fee (pro-rata floor 8982 BAR)
// [INFO] Claim order #5 by user4
//     paid    : 1219 BAR to user4, 1219 BAR claimed in total, execution fee 12 BAR at 100 bps, completed
//     escrow  : 0 FOO, 208 BAR, pending execution fee 0 FOO / 206 BAR
// [INFO] Order #5 (1234 FOO per round, 1 rounds): paid 1219 BAR after a 12 BAR execution fee (pro-rata floor 1231 BAR)
//
// [SCENARIO] 4. The pending fees go to protocol_fee; escrow keeps no FOO and only rounding dust in BAR
// [INFO] CollectPendingExecutionFee BAR by keeper
//     fee     : forwarded 206 BAR, pending 0 BAR
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: orders received 21000 BAR, owners were paid 20792 BAR, 2 BAR dust stays in escrow
//     fees    : 206 BAR at protocol_fee, keeper earned nothing
//
// [SCENARIO] done
