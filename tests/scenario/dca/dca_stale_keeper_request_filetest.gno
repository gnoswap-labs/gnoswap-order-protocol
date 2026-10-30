// PKGPATH: gno.land/r/demo/main

// DCA order - stale keeper requests. A keeper quotes a due round
// (expectedAmountIn, amountOutMin), then an owner adds an order to the group,
// or cancels one, before the request lands. The stale request reverts with
// [GNOSWAP-ORDER-DCA-032]: the round input no longer matches the quote, and
// the contract does not rescale amountOutMin to a changed orderAmount. The
// rejection moves no token and leaves the round, the schedule, and the
// pending execution fees unchanged. A second keeper then quotes again and
// runs the round, and the original stale request, retried, reverts with
// [GNOSWAP-ORDER-DCA-010], so each round executes at most once.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob, carol runtime.Realm
	keeperA, keeperB  runtime.Realm
	carolOrder        *h.Order
	staleIn, staleMin int64
)

func main(cur realm) {
	setup(cur)
	rejectARequestQuotedBeforeAnAddedOrder(cur)
	runTheRoundWithAFreshQuote(cur)
	rejectARequestQuotedBeforeACancel(cur)
	runTheNextRoundWithAFreshQuote(cur)
	settleEveryOrder(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.SetupFaucet(0, cur)
	h.CreatePool(0, cur, h.Fee500)
	h.Mint(0, cur, h.Fee500, "10000000", -10000, 10000)

	keeperA, keeperB = h.User("keeperA"), h.User("keeperB")
	h.GrantKeeper(0, cur, keeperA.Address())
	h.GrantKeeper(0, cur, keeperB.Address())

	alice, bob, carol = h.User("alice"), h.User("bob"), h.User("carol")
	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1_000, 3)
	testing.SetRealm(carol)

	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 700, 3)

	println()
}

func rejectARequestQuotedBeforeAnAddedOrder(cur realm) {
	println("[SCENARIO] 1. keeperA quotes round 1, bob adds an order, keeperA's stale request reverts with 032")
	h.SkipToNext(groupID)

	q := h.Quote(groupID)
	staleIn, staleMin = q.AmountIn, q.SwapOut
	h.Eq(int64(1_700), staleIn)
	h.Info(ufmt.Sprintf("GetExecutionQuote %s by keeperA", h.Label(groupID)))
	h.Detail("result", ufmt.Sprintf("amountIn %d FOO, expected swap out %d BAR", q.AmountIn, q.SwapOut))

	// Bob's order joins the due round: the round now sells 2200 FOO.
	testing.SetRealm(bob)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 2)
	h.Eq(int64(2_200), h.ModelGroup(groupID).OrderAmount())

	testing.SetRealm(keeperA)
	h.RejectStaleRound(0, cur, groupID, staleIn, staleMin, "[GNOSWAP-ORDER-DCA-032]")
	h.Eq(uint64(0), h.ModelGroup(groupID).Round)
	println()
}

func runTheRoundWithAFreshQuote(cur realm) {
	println("[SCENARIO] 2. keeperB quotes again and runs round 1; keeperA's retry reverts with 010")
	testing.SetRealm(keeperB)

	q := h.Quote(groupID)
	h.Info(ufmt.Sprintf("GetExecutionQuote %s by keeperB", h.Label(groupID)))
	h.Detail("result", ufmt.Sprintf("amountIn %d FOO, expected swap out %d BAR", q.AmountIn, q.SwapOut))
	h.Eq(int64(2_200), q.AmountIn)

	in, out := h.ExecuteWith(0, cur, groupID, q.AmountIn, q.SwapOut)
	h.Eq(q.AmountIn, in)
	h.Eq(q.OrderOut, out)

	// The round already ran: the schedule check rejects the retry first.
	testing.SetRealm(keeperA)
	h.RejectStaleRound(0, cur, groupID, staleIn, staleMin, "[GNOSWAP-ORDER-DCA-010]")
	h.Eq(uint64(1), h.ModelGroup(groupID).Round)
	println()
}

func rejectARequestQuotedBeforeACancel(cur realm) {
	println("[SCENARIO] 3. keeperA quotes round 2, carol cancels, keeperA's stale request reverts with 032")
	h.SkipToNext(groupID)

	q := h.Quote(groupID)
	staleIn, staleMin = q.AmountIn, q.SwapOut
	h.Eq(int64(2_200), staleIn)
	h.Info(ufmt.Sprintf("GetExecutionQuote %s by keeperA", h.Label(groupID)))
	h.Detail("result", ufmt.Sprintf("amountIn %d FOO, expected swap out %d BAR", q.AmountIn, q.SwapOut))

	// Carol leaves before round 2: her two unexecuted rounds are refunded.
	testing.SetRealm(carol)

	refund, _ := h.Cancel(0, cur, carolOrder)
	h.Eq(int64(1_400), refund)
	h.Eq(int64(1_500), h.ModelGroup(groupID).OrderAmount())

	testing.SetRealm(keeperA)
	h.RejectStaleRound(0, cur, groupID, staleIn, staleMin, "[GNOSWAP-ORDER-DCA-032]")
	h.Eq(uint64(1), h.ModelGroup(groupID).Round)
	println()
}

func runTheNextRoundWithAFreshQuote(cur realm) {
	println("[SCENARIO] 4. keeperB quotes again and runs round 2 without carol; keeperA's retry reverts with 010")
	testing.SetRealm(keeperB)

	q := h.Quote(groupID)
	h.Info(ufmt.Sprintf("GetExecutionQuote %s by keeperB", h.Label(groupID)))
	h.Detail("result", ufmt.Sprintf("amountIn %d FOO, expected swap out %d BAR", q.AmountIn, q.SwapOut))
	h.Eq(int64(1_500), q.AmountIn)

	h.ExecuteWith(0, cur, groupID, q.AmountIn, q.SwapOut)

	testing.SetRealm(keeperA)
	h.RejectStaleRound(0, cur, groupID, staleIn, staleMin, "[GNOSWAP-ORDER-DCA-010]")
	h.Eq(uint64(2), h.ModelGroup(groupID).Round)

	// The cancelled order took part in round 1 only.
	h.Eq(int64(1), carolOrder.Rounds)
	h.Ok(!carolOrder.Active, "carol's order is finished")
	println()
}

func settleEveryOrder(cur realm) {
	println("[SCENARIO] 5. The last round runs once and every order settles")
	h.SkipToNext(groupID)
	testing.SetRealm(keeperB)
	h.Execute(0, cur, groupID)
	h.Eq(uint64(3), h.ModelGroup(groupID).Round)
	h.Eq(int64(0), h.ModelGroup(groupID).OrderAmount())

	h.ClaimGroupAll(0, cur, groupID, 0, 50)

	for _, o := range h.Orders() {
		h.Ok(!h.OrderExists(o.ID), "settled and deleted")
		h.Info(ufmt.Sprintf("Order #%d of %s: executed rounds %d, paid %d BAR, refunded %d FOO",
			o.ID, h.Name(o.Owner), o.Rounds, o.Paid, o.Refunded))
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Info(ufmt.Sprintf("Escrow: 0 FOO, %d BAR dust", h.Escrow(h.BarPath)))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeperA
// [INFO] GrantRole DCAKeeperRole to keeperB
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 700 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 2100 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 5100 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. keeperA quotes round 1, bob adds an order, keeperA's stale request reverts with 032
// [INFO] GetExecutionQuote FOO>BAR:60:0 by keeperA
//     result  : amountIn 1700 FOO, expected swap out 1696 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 2 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-2, deposit 1000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 6100 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperA
//     input   : expectedAmountIn 1700, amountOutMin 1696
//     group   : round 0, orderAmount 2200 FOO, next round at 1234567920, now 1234567920
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-032]"
//     state   : unchanged: round 0, escrow 6100 FOO / 0 BAR, protocol_fee 0 BAR, pending execution fee 0 BAR
//
// [SCENARIO] 2. keeperB quotes again and runs round 1; keeperA's retry reverts with 010
// [INFO] GetExecutionQuote FOO>BAR:60:0 by keeperB
//     result  : amountIn 2200 FOO, expected swap out 2194 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperB
//     input   : expectedAmountIn 2200, amountOutMin 2194
//     round   : 1, sold 2200 FOO, swap out 2194 BAR, router fee 3 BAR, execution fee 3 BAR
//     orders  : receive 2191 BAR, next round at 1234567980
//     escrow  : 3900 FOO, 2191 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperA
//     input   : expectedAmountIn 1700, amountOutMin 1696
//     group   : round 1, orderAmount 2200 FOO, next round at 1234567980, now 1234567920
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
//     state   : unchanged: round 1, escrow 3900 FOO / 2191 BAR, protocol_fee 6 BAR, pending execution fee 0 BAR
//
// [SCENARIO] 3. keeperA quotes round 2, carol cancels, keeperA's stale request reverts with 032
// [INFO] GetExecutionQuote FOO>BAR:60:0 by keeperA
//     result  : amountIn 2200 FOO, expected swap out 2194 BAR
// [INFO] CancelOrder order #2 by carol
//     refund  : 1400 FOO
//     paid    : 697 BAR to carol, 697 BAR claimed in total, completed
//     escrow  : 2500 FOO, 1494 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperA
//     input   : expectedAmountIn 2200, amountOutMin 2194
//     group   : round 1, orderAmount 1500 FOO, next round at 1234567980, now 1234567980
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-032]"
//     state   : unchanged: round 1, escrow 2500 FOO / 1494 BAR, protocol_fee 6 BAR, pending execution fee 0 BAR
//
// [SCENARIO] 4. keeperB quotes again and runs round 2 without carol; keeperA's retry reverts with 010
// [INFO] GetExecutionQuote FOO>BAR:60:0 by keeperB
//     result  : amountIn 1500 FOO, expected swap out 1496 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperB
//     input   : expectedAmountIn 1500, amountOutMin 1496
//     round   : 2, sold 1500 FOO, swap out 1496 BAR, router fee 2 BAR, execution fee 2 BAR
//     orders  : receive 1494 BAR, next round at 1234568040
//     escrow  : 1000 FOO, 2988 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperA
//     input   : expectedAmountIn 2200, amountOutMin 2194
//     group   : round 2, orderAmount 1000 FOO, next round at 1234568040, now 1234567980
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-010]"
//     state   : unchanged: round 2, escrow 1000 FOO / 2988 BAR, protocol_fee 10 BAR, pending execution fee 0 BAR
//
// [SCENARIO] 5. The last round runs once and every order settles
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeperB
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 3, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 1 BAR
//     orders  : receive 996 BAR, next round at 1234568100
//     escrow  : 0 FOO, 3984 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeperB
//     input   : startAfterID 0, maxCount 50
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 2987 BAR to alice, 2987 BAR claimed in total, completed
//     order #3: 995 BAR to bob, 995 BAR claimed in total, completed
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #1 of alice: executed rounds 3, paid 2987 BAR, refunded 0 FOO
// [INFO] Order #2 of carol: executed rounds 1, paid 697 BAR, refunded 1400 FOO
// [INFO] Order #3 of bob: executed rounds 2, paid 995 BAR, refunded 0 FOO
// [INFO] Escrow: 0 FOO, 2 BAR dust
//
// [SCENARIO] done
