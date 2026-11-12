// PKGPATH: gno.land/r/demo/main

// DCA order - individual claims, ClaimGroupOrders pages and cancellations
// against the same accrued output. Six orders of four rounds run three
// rounds; two owners claim directly, the keeper claims the first page of
// three, then the order the cursor points at and an order the page has not
// reached are cancelled, and pagination resumes from the cursor of the
// deleted order. Every owner is paid exactly once, refunds cover only the
// remaining round, cancelled orders leave the next round, execution logs
// are released once, and the other orders' claimable output never moves.
// Each payout is net of the order's 30 bps execution fee on its lifetime
// gross output; round 4 forwards the fees the earlier payouts left pending.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const (
	orderCount = 6
	roundCount = 4
	pageSize   = 3
)

var (
	groupID = h.FooBar(h.Minute)

	orders []*h.Order
	cursor uint64
)

func main(cur realm) {
	setup(cur)
	createOrders(cur)
	runThreeRounds(cur)
	claimDirectly(cur)
	claimFirstPage(cur)
	cancelProcessedAndPendingOrders(cur)
	resumePagination(cur)
	runFinalRoundAndSettle(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 30)
	println()
}

func createOrders(cur realm) {
	println("[SCENARIO] 1. Six owners create four-round orders in one group")

	for i := 0; i < orderCount; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(1000+i*250), roundCount))
	}

	group := h.MustGroup(dca.GetGroup(groupID))
	h.Eq(int64(orderCount), group.ActiveOrderCount())
	h.Eq(int64(1000+1250+1500+1750+2000+2250), group.OrderAmount())
	h.Info(ufmt.Sprintf("Group FOO>BAR:60:0 has %d active orders selling %d FOO per round", group.ActiveOrderCount(), group.OrderAmount()))
	println()
}

func runThreeRounds(cur realm) {
	println("[SCENARIO] 2. Rounds 1-3 run; every order's first log (rounds 1-3) is ready to release")

	testing.SetRealm(h.KeeperRealm)

	for round := 1; round <= 3; round++ {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	for _, o := range orders {
		h.Eq(int64(2), h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount())
		h.Ok(dca.GetClaimableAmount(o.ID) > 0, "accrued output")
	}

	h.Info("Every order holds 2 execution logs (rounds 1-3 and 4) and accrued output")
	println()
}

func claimDirectly(cur realm) {
	println("[SCENARIO] 3. user1 and user4 claim directly; the other orders keep their entitlement")

	for _, i := range []int{1, 4} {
		before := claimableOfOthers(i)

		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		h.Claim(0, cur, orders[i])

		// The claim released the rounds 1-3 log only.
		h.Eq(int64(1), h.MustOrder(dca.GetOrder(orders[i].ID)).ExecutionLogCount())
		h.Eq(int64(0), dca.GetClaimableAmount(orders[i].ID))
		assertClaimableOfOthers(i, before)
	}

	println()
}

func claimFirstPage(cur realm) {
	println("[SCENARIO] 4. The keeper claims the first page of three orders (#1-#3)")

	before := claimableOfOthers(0, 1, 2)
	logsOfOrder2 := h.MustOrder(dca.GetOrder(orders[1].ID)).ExecutionLogCount()

	testing.SetRealm(h.KeeperRealm)

	var claimed int

	claimed, cursor = h.ClaimGroup(0, cur, groupID, 0, pageSize)

	// #2 was claimed directly: the page pays it nothing and releases no log twice.
	h.Eq(2, claimed)
	h.Eq(orders[2].ID, cursor)
	h.Eq(logsOfOrder2, h.MustOrder(dca.GetOrder(orders[1].ID)).ExecutionLogCount())

	for _, i := range []int{0, 1, 2} {
		h.Eq(int64(0), dca.GetClaimableAmount(orders[i].ID))
		h.Eq(int64(1), h.MustOrder(dca.GetOrder(orders[i].ID)).ExecutionLogCount())
	}

	assertClaimableOfOthers(-1, before)
	h.Info(ufmt.Sprintf("The page claimed %d orders and stopped at cursor #%d", claimed, cursor))
	println()
}

func cancelProcessedAndPendingOrders(cur realm) {
	println("[SCENARIO] 5. Cancel #3 (claimed by the page, the cursor) and #6 (not reached by any page)")

	group := h.MustGroup(dca.GetGroup(groupID))
	orderAmount := group.OrderAmount()

	// #3 was paid by the page: its cancel refunds the last round only and pays nothing.
	before := claimableOfOthers(2)

	testing.SetRealm(h.User("user2"))
	refund, paid := h.Cancel(0, cur, orders[2])
	h.Eq(orders[2].Ape*1, refund)
	h.Eq(int64(0), paid)
	assertClaimableOfOthers(2, before)

	// #6 was not reached: its cancel pays rounds 1-3 and refunds the last round.
	owed := dca.GetClaimableAmount(orders[5].ID)
	h.Ok(owed > 0, "#6 has accrued output")

	before = claimableOfOthers(2, 5)

	testing.SetRealm(h.User("user5"))
	refund, paid = h.Cancel(0, cur, orders[5])
	h.Eq(orders[5].Ape*1, refund)
	h.Eq(owed, paid)
	assertClaimableOfOthers(5, before)

	for _, i := range []int{2, 5} {
		h.Ok(!h.OrderExists(orders[i].ID), "cancelled order deleted with its logs")
		h.Eq(int64(0), orders[i].LogCount())
	}

	group = h.MustGroup(dca.GetGroup(groupID))
	h.Eq(orderAmount-orders[2].Ape-orders[5].Ape, group.OrderAmount())
	h.Eq(int64(orderCount-2), group.ActiveOrderCount())
	h.Info(ufmt.Sprintf("Group orderAmount %d FOO -> %d FOO (minus #3 %d FOO and #6 %d FOO), %d active orders",
		orderAmount, group.OrderAmount(), orders[2].Ape, orders[5].Ape, group.ActiveOrderCount()))
	println()
}

func resumePagination(cur realm) {
	println("[SCENARIO] 6. Pagination resumes after the deleted order #3")

	h.Ok(!h.OrderExists(cursor), "the cursor points at a deleted order")

	testing.SetRealm(h.KeeperRealm)

	claimed, next := h.ClaimGroup(0, cur, groupID, cursor, pageSize)

	// #4 is examined and paid; #5 was claimed directly and #6 is gone.
	h.Eq(1, claimed)
	h.Eq(uint64(0), next)
	h.Eq(int64(0), dca.GetClaimableAmount(orders[3].ID))
	h.Eq(int64(1), h.MustOrder(dca.GetOrder(orders[3].ID)).ExecutionLogCount())
	h.Eq(int64(1), h.MustOrder(dca.GetOrder(orders[4].ID)).ExecutionLogCount())
	h.Info(ufmt.Sprintf("The page from #%d claimed %d order and returned cursor %d", cursor, claimed, next))
	println()
}

func runFinalRoundAndSettle(cur realm) {
	println("[SCENARIO] 7. Round 4 sells only the four remaining orders; everyone settles once")

	remaining := []int{0, 1, 3, 4}
	wantIn := int64(0)

	for _, i := range remaining {
		wantIn += orders[i].Ape
	}

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	in, _ := h.Execute(0, cur, groupID)
	h.Eq(wantIn, in)

	h.ClaimGroupAll(0, cur, groupID, 0, pageSize)

	// Each owner was paid once for every round its order took part in, net
	// of floor(gross * 30 / 10000) on its lifetime gross output.
	wantPaid := []int64{3980, 4975, 4479, 6965, 7960, 6718}
	wantFee := []int64{11, 14, 13, 20, 23, 20}
	wantRefunded := []int64{0, 0, 1500, 0, 0, 2250}

	for i, o := range orders {
		h.Eq(wantPaid[i], o.Paid)
		h.Eq(wantFee[i], o.Fee)
		h.Eq(int64(30), o.Rate)
		h.Eq((wantPaid[i]+wantFee[i])*30/10_000, wantFee[i])
		h.Eq(wantRefunded[i], o.Refunded)
		h.Ok(!h.OrderExists(o.ID), "settled and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		h.Eq(int64(roundCount)*o.Ape-o.Refunded, int64(o.Rounds)*o.Ape)
		h.Info(ufmt.Sprintf("Order #%d of user%d: %d rounds, paid %d BAR, execution fee %d BAR, refunded %d FOO", o.ID, i, o.Rounds, o.Paid, o.Fee, o.Refunded))
	}

	// Round 4 forwarded the fees of the payouts after round 3; the payouts
	// after round 4 keep theirs pending.
	h.Eq(int64(35077), h.TotalPaid(h.BarPath))
	h.Eq(int64(101), h.TotalCharged(h.BarPath))
	h.Eq(int64(84), h.TotalForwarded(h.BarPath))
	h.Eq(int64(17), h.PendingExecutionFee(h.BarPath))
	h.Eq(int64(0), h.Escrow(h.FooPath))

	totalOut := h.ModelGroup(groupID).TotalOut
	h.Eq(totalOut-h.TotalPaid(h.BarPath)-h.TotalForwarded(h.BarPath), h.Escrow(h.BarPath))
	dust := h.Escrow(h.BarPath) - h.PendingExecutionFee(h.BarPath)
	h.Ok(dust >= 0 && dust <= int64(orderCount), "only rounding dust stays besides the pending fee")
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, execution fees %d BAR (%d forwarded, %d pending), %d BAR dust stays in escrow",
		totalOut, h.TotalPaid(h.BarPath), h.TotalCharged(h.BarPath), h.TotalForwarded(h.BarPath), h.PendingExecutionFee(h.BarPath), dust))
	println()
}

// claimableOfOthers snapshots the claimable output of every active order
// except the given indexes.
func claimableOfOthers(except ...int) map[int]int64 {
	snapshot := map[int]int64{}

	for i, o := range orders {
		if contains(except, i) || !o.Active {
			continue
		}

		snapshot[i] = dca.GetClaimableAmount(o.ID)
	}

	return snapshot
}

// assertClaimableOfOthers checks that the snapshotted orders, other than
// skip, still have the same claimable output.
func assertClaimableOfOthers(skip int, snapshot map[int]int64) {
	for i := 0; i < orderCount; i++ {
		amount, ok := snapshot[i]
		if !ok || i == skip {
			continue
		}

		h.Eq(amount, dca.GetClaimableAmount(orders[i].ID))
	}
}

func contains(values []int, value int) bool {
	for _, v := range values {
		if v == value {
			return true
		}
	}

	return false
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 30 bps
//
// [SCENARIO] 1. Six owners create four-round orders in one group
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds, execution fee 30 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 4000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1250 FOO per round, 4 rounds, execution fee 30 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-4, deposit 5000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 9000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1500 FOO per round, 4 rounds, execution fee 30 bps
//     order   : #3 in FOO>BAR:60:0, rounds 1-4, deposit 6000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 15000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1750 FOO per round, 4 rounds, execution fee 30 bps
//     order   : #4 in FOO>BAR:60:0, rounds 1-4, deposit 7000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 22000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 4 rounds, execution fee 30 bps
//     order   : #5 in FOO>BAR:60:0, rounds 1-4, deposit 8000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 30000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2250 FOO per round, 4 rounds, execution fee 30 bps
//     order   : #6 in FOO>BAR:60:0, rounds 1-4, deposit 9000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 39000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Group FOO>BAR:60:0 has 6 active orders selling 9750 FOO per round
//
// [SCENARIO] 2. Rounds 1-3 run; every order's first log (rounds 1-3) is ready to release
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 9750, amountOutMin 9741
//     round   : 1, sold 9750 FOO, swap out 9741 BAR, max order fee rate 30 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 9741 BAR before their execution fees, next round at 1234567980
//     escrow  : 29250 FOO, 9741 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 9750, amountOutMin 9733
//     round   : 2, sold 9750 FOO, swap out 9733 BAR, max order fee rate 30 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 9733 BAR before their execution fees, next round at 1234568040
//     escrow  : 19500 FOO, 19474 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 9750, amountOutMin 9726
//     round   : 3, sold 9750 FOO, swap out 9726 BAR, max order fee rate 30 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 9726 BAR before their execution fees, next round at 1234568100
//     escrow  : 9750 FOO, 29200 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Every order holds 2 execution logs (rounds 1-3 and 4) and accrued output
//
// [SCENARIO] 3. user1 and user4 claim directly; the other orders keep their entitlement
// [INFO] Claim order #2 by user1
//     paid    : 3732 BAR to user1, 3732 BAR claimed in total, execution fee 11 BAR at 30 bps, active
//     logs    : rounds 4
//     escrow  : 9750 FOO, 25468 BAR, pending execution fee 0 FOO / 11 BAR
// [INFO] Claim order #5 by user4
//     paid    : 5972 BAR to user4, 5972 BAR claimed in total, execution fee 17 BAR at 30 bps, active
//     logs    : rounds 4
//     escrow  : 9750 FOO, 19496 BAR, pending execution fee 0 FOO / 28 BAR
//
// [SCENARIO] 4. The keeper claims the first page of three orders (#1-#3)
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 3
//     result  : examined 3, claimed 2, next cursor 3
//     order #1: 2986 BAR to user0, 2986 BAR claimed in total, execution fee 8 BAR at 30 bps, active, logs rounds 4
//     order #3: 4479 BAR to user2, 4479 BAR claimed in total, execution fee 13 BAR at 30 bps, active, logs rounds 4
//     escrow  : 9750 FOO, 12031 BAR, pending execution fee 0 FOO / 49 BAR
// [INFO] The page claimed 2 orders and stopped at cursor #3
//
// [SCENARIO] 5. Cancel #3 (claimed by the page, the cursor) and #6 (not reached by any page)
// [INFO] CancelOrder order #3 by user2
//     refund  : 1500 FOO
//     paid    : 0 BAR to user2, 4479 BAR claimed in total, execution fee 13 BAR at 30 bps, completed
//     escrow  : 8250 FOO, 12031 BAR, pending execution fee 0 FOO / 49 BAR
// [INFO] CancelOrder order #6 by user5
//     refund  : 2250 FOO
//     paid    : 6718 BAR to user5, 6718 BAR claimed in total, execution fee 20 BAR at 30 bps, completed
//     escrow  : 6000 FOO, 5313 BAR, pending execution fee 0 FOO / 69 BAR
// [INFO] Group orderAmount 9750 FOO -> 6000 FOO (minus #3 1500 FOO and #6 2250 FOO), 4 active orders
//
// [SCENARIO] 6. Pagination resumes after the deleted order #3
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 3, maxCount 3
//     result  : examined 2, claimed 1, next cursor 0
//     order #4: 5226 BAR to user3, 5226 BAR claimed in total, execution fee 15 BAR at 30 bps, active, logs rounds 4
//     escrow  : 6000 FOO, 87 BAR, pending execution fee 0 FOO / 84 BAR
// [INFO] The page from #3 claimed 1 order and returned cursor 0
//
// [SCENARIO] 7. Round 4 sells only the four remaining orders; everyone settles once
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 6000, amountOutMin 5981
//     round   : 4, sold 6000 FOO, swap out 5981 BAR, max order fee rate 30 bps, pending execution fee forwarded 84 BAR
//     orders  : receive 5981 BAR before their execution fees, next round at 1234568160
//     escrow  : 0 FOO, 5984 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 3
//     result  : examined 3, claimed 3, next cursor 4
//     order #1: 994 BAR to user0, 3980 BAR claimed in total, execution fee 11 BAR at 30 bps, completed
//     order #2: 1243 BAR to user1, 4975 BAR claimed in total, execution fee 14 BAR at 30 bps, completed
//     order #4: 1739 BAR to user3, 6965 BAR claimed in total, execution fee 20 BAR at 30 bps, completed
//     escrow  : 0 FOO, 2008 BAR, pending execution fee 0 FOO / 11 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 4, maxCount 3
//     result  : examined 1, claimed 1, next cursor 0
//     order #5: 1988 BAR to user4, 7960 BAR claimed in total, execution fee 23 BAR at 30 bps, completed
//     escrow  : 0 FOO, 20 BAR, pending execution fee 0 FOO / 17 BAR
// [INFO] Order #1 of user0: 4 rounds, paid 3980 BAR, execution fee 11 BAR, refunded 0 FOO
// [INFO] Order #2 of user1: 4 rounds, paid 4975 BAR, execution fee 14 BAR, refunded 0 FOO
// [INFO] Order #3 of user2: 3 rounds, paid 4479 BAR, execution fee 13 BAR, refunded 1500 FOO
// [INFO] Order #4 of user3: 4 rounds, paid 6965 BAR, execution fee 20 BAR, refunded 0 FOO
// [INFO] Order #5 of user4: 4 rounds, paid 7960 BAR, execution fee 23 BAR, refunded 0 FOO
// [INFO] Order #6 of user5: 3 rounds, paid 6718 BAR, execution fee 20 BAR, refunded 2250 FOO
// [INFO] Total: orders received 35181 BAR, owners were paid 35077 BAR, execution fees 101 BAR (84 forwarded, 17 pending), 3 BAR dust stays in escrow
//
// [SCENARIO] done
