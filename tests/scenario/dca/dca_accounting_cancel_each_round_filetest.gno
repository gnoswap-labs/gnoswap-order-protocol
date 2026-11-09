// PKGPATH: gno.land/r/demo/main

// DCA order - one order is cancelled every round. Each cancel refunds
// exactly the input of the order's unexecuted rounds, pays its accrued
// output, lowers the group orderAmount by its amount, deletes its execution
// logs, and leaves the other orders' claimable output unchanged. With no
// creation fee, a cancel before any round returns the whole deposit.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	orders []*h.Order
	users  []runtime.Realm
)

func main(cur realm) {
	setup(cur)
	cancelBeforeAnyRound(cur)
	cancelAfterEachRound(cur)
	cancelCompletedOrder(cur)
	checkEscrow()

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 150)
	println()
}

func cancelBeforeAnyRound(cur realm) {
	println("[SCENARIO] 1. Seven 6-round orders; one is cancelled before any round")

	for i := 0; i < 7; i++ {
		users = append(users, h.User(ufmt.Sprintf("user%d", i)))
		testing.SetRealm(users[i])
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(1200+i*311), 6))
	}

	testing.SetRealm(users[0])

	refund, claimed := h.Cancel(0, cur, orders[0])
	h.Eq(orders[0].Ape*6, refund)
	h.Eq(int64(0), claimed)
	// The owner gets back the whole deposit.
	h.Eq(orders[0].Ape*6, h.BalanceOf(h.FooPath, orders[0].Owner))
	_, err := dca.GetOrderExecutionLogs(orders[0].ID, 10)
	h.Ok(err != nil, "a cancelled order's logs are gone with it")
	h.Info(ufmt.Sprintf("Order #%d got its whole deposit back: %d FOO; its execution logs are gone", orders[0].ID, refund))
	println()
}

func cancelAfterEachRound(cur realm) {
	println("[SCENARIO] 2. Each round executes, then the next order is cancelled")

	g := h.ModelGroup(groupID)

	for i := 1; i < 6; i++ {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)

		o := orders[i]
		others := map[uint64]int64{}

		for _, x := range orders {
			if x.Active && x.ID != o.ID {
				others[x.ID] = dca.GetClaimableAmount(x.ID)
			}
		}

		amountBefore := g.OrderAmount()
		wantRefund := o.Ape * int64(o.End-g.Round)
		wantClaim := o.Owed()

		testing.SetRealm(users[i])

		refund, claimed := h.Cancel(0, cur, o)
		h.Eq(wantRefund, refund)
		h.Eq(wantClaim, claimed)
		h.Eq(amountBefore-o.Ape, h.MustGroup(dca.GetGroup(groupID)).OrderAmount())

		for id, amount := range others {
			h.Eq(amount, dca.GetClaimableAmount(id))
		}

		h.Info(ufmt.Sprintf("Round %d: order #%d cancelled with a %d FOO refund and %d BAR paid; group orderAmount %d -> %d FOO",
			g.Round, o.ID, refund, claimed, amountBefore, g.OrderAmount()))
	}

	println()
}

func cancelCompletedOrder(cur realm) {
	println("[SCENARIO] 3. The last order runs to the end; cancelling it completes it with no refund")

	g := h.ModelGroup(groupID)
	last := orders[6]

	testing.SetRealm(h.KeeperRealm)

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	testing.SetRealm(users[6])

	refund, claimed := h.Cancel(0, cur, last)
	h.Eq(int64(0), refund)
	h.Ok(claimed > 0, "the completed order is paid")
	h.Aborts("[GNOSWAP-ORDER-DCA-006]", func() { dca.CancelOrder(cross(cur), last.ID) })
	h.Info(ufmt.Sprintf("Order #%d completed: no refund, %d BAR paid (pro-rata floor %d BAR)", last.ID, claimed, last.FloorSum))
	println()
}

func checkEscrow() {
	println("[SCENARIO] 4. Escrow: no FOO left, only rounding dust in BAR")

	g := h.ModelGroup(groupID)
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	h.Ok(dust <= int64(len(orders)), "dust bounded")

	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow", g.TotalOut, h.TotalPaid(h.BarPath), dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 150 bps
//
// [SCENARIO] 1. Seven 6-round orders; one is cancelled before any round
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1200 FOO per round, 6 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-6, deposit 7200 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 7200 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1511 FOO per round, 6 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-6, deposit 9066 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 16266 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1822 FOO per round, 6 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-6, deposit 10932 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 27198 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2133 FOO per round, 6 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 1-6, deposit 12798 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 39996 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2444 FOO per round, 6 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 1-6, deposit 14664 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 54660 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2755 FOO per round, 6 rounds
//     order   : #6 in FOO>BAR:60:0, rounds 1-6, deposit 16530 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 71190 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user6
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3066 FOO per round, 6 rounds
//     order   : #7 in FOO>BAR:60:0, rounds 1-6, deposit 18396 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 89586 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #1 by user0
//     refund  : 7200 FOO
//     paid    : 0 BAR to user0, 0 BAR claimed in total, completed
//     escrow  : 82386 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #1 got its whole deposit back: 7200 FOO; its execution logs are gone
//
// [SCENARIO] 2. Each round executes, then the next order is cancelled
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13731, amountOutMin 13716
//     round   : 1, sold 13731 FOO, swap out 13716 BAR, execution fee 205 BAR
//     orders  : receive 13511 BAR, next round at 1234567980
//     escrow  : 68655 FOO, 13511 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #2 by user1
//     refund  : 7555 FOO
//     paid    : 1486 BAR to user1, 1486 BAR claimed in total, completed
//     escrow  : 61100 FOO, 12025 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1: order #2 cancelled with a 7555 FOO refund and 1486 BAR paid; group orderAmount 13731 -> 12220 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 12220, amountOutMin 12193
//     round   : 2, sold 12220 FOO, swap out 12193 BAR, execution fee 182 BAR
//     orders  : receive 12011 BAR, next round at 1234568040
//     escrow  : 48880 FOO, 24036 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #3 by user2
//     refund  : 7288 FOO
//     paid    : 3583 BAR to user2, 3583 BAR claimed in total, completed
//     escrow  : 41592 FOO, 20453 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2: order #3 cancelled with a 7288 FOO refund and 3583 BAR paid; group orderAmount 12220 -> 10398 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 10398, amountOutMin 10366
//     round   : 3, sold 10398 FOO, swap out 10366 BAR, execution fee 155 BAR
//     orders  : receive 10211 BAR, next round at 1234568100
//     escrow  : 31194 FOO, 30664 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #4 by user3
//     refund  : 6399 FOO
//     paid    : 6289 BAR to user3, 6289 BAR claimed in total, completed
//     escrow  : 24795 FOO, 24375 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3: order #4 cancelled with a 6399 FOO refund and 6289 BAR paid; group orderAmount 10398 -> 8265 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 8265, amountOutMin 8233
//     round   : 4, sold 8265 FOO, swap out 8233 BAR, execution fee 123 BAR
//     orders  : receive 8110 BAR, next round at 1234568160
//     escrow  : 16530 FOO, 32485 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #5 by user4
//     refund  : 4888 FOO
//     paid    : 9605 BAR to user4, 9605 BAR claimed in total, completed
//     escrow  : 11642 FOO, 22880 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4: order #5 cancelled with a 4888 FOO refund and 9605 BAR paid; group orderAmount 8265 -> 5821 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 5821, amountOutMin 5796
//     round   : 5, sold 5821 FOO, swap out 5796 BAR, execution fee 86 BAR
//     orders  : receive 5710 BAR, next round at 1234568220
//     escrow  : 5821 FOO, 28590 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #6 by user5
//     refund  : 2755 FOO
//     paid    : 13529 BAR to user5, 13529 BAR claimed in total, completed
//     escrow  : 3066 FOO, 15061 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5: order #6 cancelled with a 2755 FOO refund and 13529 BAR paid; group orderAmount 5821 -> 3066 FOO
//
// [SCENARIO] 3. The last order runs to the end; cancelling it completes it with no refund
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3066, amountOutMin 3051
//     round   : 6, sold 3066 FOO, swap out 3051 BAR, execution fee 45 BAR
//     orders  : receive 3006 BAR, next round at 1234568280
//     escrow  : 0 FOO, 18067 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #7 by user6
//     refund  : 0 FOO
//     paid    : 18063 BAR to user6, 18063 BAR claimed in total, completed
//     escrow  : 0 FOO, 4 BAR, pending execution fee 0 FOO / 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-006]"
// [INFO] Order #7 completed: no refund, 18063 BAR paid (pro-rata floor 18060 BAR)
//
// [SCENARIO] 4. Escrow: no FOO left, only rounding dust in BAR
// [INFO] Total: orders received 52559 BAR, owners were paid 52555 BAR, 4 BAR dust stays in escrow
//
// [SCENARIO] done
