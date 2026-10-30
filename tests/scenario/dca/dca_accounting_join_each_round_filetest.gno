// PKGPATH: gno.land/r/demo/main

// DCA order - accounting when a new order joins one group every round until
// every order ends: deposits (exactly the input), escrow, the round's single
// execution fee taken from the swap output and sent to protocol_fee with the
// router fee, nothing to the keeper, per-order claims (Q128
// accumulator), and final dust, all checked exactly by the harness model.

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
	checkEscrow()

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
		paid := h.Claim(0, cur, o)
		h.Info(ufmt.Sprintf("Order #%d (%d FOO per round, %d rounds): paid %d BAR (pro-rata floor %d BAR)", o.ID, o.Ape, o.Rounds, paid, o.FloorSum))
	}

	println()
}

func checkEscrow() {
	println("[SCENARIO] 4. Escrow keeps no FOO and only rounding dust in BAR")

	g := h.ModelGroup(groupID)
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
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
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 1, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 988 BAR, next round at 1234567980
//     escrow  : 2000 FOO, 988 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1 sold 1000 FOO; orders received 988 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 2-3, deposit 5000 FOO, next round at 1234567980
//     logs    : rounds 2-3
//     escrow  : 7000 FOO, 988 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3492
//     round   : 2, sold 3500 FOO, swap out 3492 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3458 BAR, next round at 1234568040
//     escrow  : 3500 FOO, 4446 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2 sold 3500 FOO; orders received 3458 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 700 FOO per round, 4 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 3-6, deposit 2800 FOO, next round at 1234568040
//     logs    : rounds 3-5, 6
//     escrow  : 6300 FOO, 4446 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4200, amountOutMin 4188
//     round   : 3, sold 4200 FOO, swap out 4188 BAR, router fee 6 BAR, execution fee 41 BAR
//     orders  : receive 4147 BAR, next round at 1234568100
//     escrow  : 2100 FOO, 8593 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3 sold 4200 FOO; orders received 4147 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 3 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 4-6, deposit 9000 FOO, next round at 1234568100
//     logs    : rounds 4-6
//     escrow  : 11100 FOO, 8593 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3700, amountOutMin 3689
//     round   : 4, sold 3700 FOO, swap out 3689 BAR, router fee 5 BAR, execution fee 36 BAR
//     orders  : receive 3653 BAR, next round at 1234568160
//     escrow  : 7400 FOO, 12246 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4 sold 3700 FOO; orders received 3653 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1234 FOO per round, 1 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 5, deposit 1234 FOO, next round at 1234568160
//     logs    : rounds 5
//     escrow  : 8634 FOO, 12246 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4934, amountOutMin 4918
//     round   : 5, sold 4934 FOO, swap out 4918 BAR, router fee 7 BAR, execution fee 49 BAR
//     orders  : receive 4869 BAR, next round at 1234568220
//     escrow  : 3700 FOO, 17115 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5 sold 4934 FOO; orders received 4869 BAR
//
// [SCENARIO] 2. Rounds keep running until every order ended
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3700, amountOutMin 3687
//     round   : 6, sold 3700 FOO, swap out 3687 BAR, router fee 5 BAR, execution fee 36 BAR
//     orders  : receive 3651 BAR, next round at 1234568280
//     escrow  : 0 FOO, 20766 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6 sold 3700 FOO; orders received 3651 BAR
// [INFO] GetExecutableGroups: none, every order ended after round 6
//
// [SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted
// [INFO] Claim order #1 by user0
//     paid    : 2963 BAR to user0, 2963 BAR claimed in total, completed
//     escrow  : 0 FOO, 17803 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #1 (1000 FOO per round, 3 rounds): paid 2963 BAR (pro-rata floor 2963 BAR)
// [INFO] Claim order #2 by user1
//     paid    : 4938 BAR to user1, 4938 BAR claimed in total, completed
//     escrow  : 0 FOO, 12865 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #2 (2500 FOO per round, 2 rounds): paid 4938 BAR (pro-rata floor 4938 BAR)
// [INFO] Claim order #3 by user2
//     paid    : 2763 BAR to user2, 2763 BAR claimed in total, completed
//     escrow  : 0 FOO, 10102 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #3 (700 FOO per round, 4 rounds): paid 2763 BAR (pro-rata floor 2762 BAR)
// [INFO] Claim order #4 by user3
//     paid    : 8882 BAR to user3, 8882 BAR claimed in total, completed
//     escrow  : 0 FOO, 1220 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #4 (3000 FOO per round, 3 rounds): paid 8882 BAR (pro-rata floor 8881 BAR)
// [INFO] Claim order #5 by user4
//     paid    : 1217 BAR to user4, 1217 BAR claimed in total, completed
//     escrow  : 0 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #5 (1234 FOO per round, 1 rounds): paid 1217 BAR (pro-rata floor 1217 BAR)
//
// [SCENARIO] 4. Escrow keeps no FOO and only rounding dust in BAR
// [INFO] Total: orders received 20766 BAR, owners were paid 20763 BAR, 3 BAR dust stays in escrow
//     fees    : 234 BAR at protocol_fee, keeper earned nothing
//
// [SCENARIO] done
