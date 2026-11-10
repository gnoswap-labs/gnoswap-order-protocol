// PKGPATH: gno.land/r/demo/main

// DCA order - two keepers race for the same round. keeper1 and keeper2 both
// hold the DCA keeper role and quote the same due round. keeper1's swap runs
// the round; keeper2's swap for the same group, sent right after in the same
// block with its own quote, reverts with [GNOSWAP-ORDER-DCA-009]: the round
// is no longer due, and the schedule is checked before the quoted input, so
// an unchanged orderAmount never reaches the 022 check. The rejection moves
// nothing, so the round runs exactly once. At the next slot keeper2 runs the
// round; once keeper1 is revoked it fails with 016 while keeper2 still works.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob       runtime.Realm
	keeper1, keeper2 runtime.Realm

	quote1, quote2 h.RoundQuote
)

func main(cur realm) {
	setup(cur)
	bothKeepersQuoteTheDueRound()
	keeper1RunsTheRound(cur)
	keeper2IsRejectedInTheSameBlock(cur)
	keeper2RunsTheNextRound(cur)
	revokedKeeper1IsRejected(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.SetupFaucet(0, cur)
	h.CreatePool(0, cur, h.Fee500)
	h.Mint(0, cur, h.Fee500, "10000000", -10000, 10000)

	keeper1, keeper2 = h.User("keeper1"), h.User("keeper2")
	h.GrantKeeper(0, cur, keeper1.Address())
	h.GrantKeeper(0, cur, keeper2.Address())

	alice, bob = h.User("alice"), h.User("bob")
	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1_000, 4)
	testing.SetRealm(bob)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2_500, 4)
	println()
}

func bothKeepersQuoteTheDueRound() {
	println("[SCENARIO] 1. The round is due; keeper1 and keeper2 quote it")
	h.SkipToNext(groupID)

	quote1 = h.Quote(groupID)
	quote2 = h.Quote(groupID)
	h.Eq(quote1.AmountIn, quote2.AmountIn)
	h.Eq(quote1.SwapOut, quote2.SwapOut)
	h.Eq(int64(3_500), quote1.AmountIn)

	for i, q := range []h.RoundQuote{quote1, quote2} {
		h.Info(ufmt.Sprintf("GetExecutionQuote %s by keeper%d", h.Label(groupID), i+1))
		h.Detail("result", ufmt.Sprintf("amountIn %d FOO, expected swap out %d BAR, max order fee rate %d bps, execution fee at most %d BAR, orders keep at least %d BAR",
			q.AmountIn, q.SwapOut, q.MaxFeeRate, q.ExecutionFee, q.OrderOut))
	}

	println()
}

func keeper1RunsTheRound(cur realm) {
	println("[SCENARIO] 2. keeper1's swap runs round 1")
	testing.SetRealm(keeper1)

	in, out := h.ExecuteWith(0, cur, groupID, quote1.AmountIn, quote1.SwapOut)
	h.Eq(quote1.AmountIn, in)
	h.Eq(quote1.SwapOut, out) // the round charges no fee: the whole swap output is credited
	h.Eq(uint64(1), h.ModelGroup(groupID).Round)
	println()
}

func keeper2IsRejectedInTheSameBlock(cur realm) {
	println("[SCENARIO] 3. keeper2's swap for the same round, in the same block, reverts and moves nothing")
	testing.SetRealm(keeper2)

	// Same block: the clock has not moved since keeper1's round.
	g := h.ModelGroup(groupID)
	h.Ok(h.Now() < g.Next, "the next round is not due yet")

	// The orderAmount is unchanged, so the quote would still match;
	// the schedule check comes first and rejects the round as not due.
	h.Eq(quote2.AmountIn, g.OrderAmount())
	h.RejectStaleRound(0, cur, groupID, quote2.AmountIn, quote2.SwapOut, "[GNOSWAP-ORDER-DCA-009]")

	h.Eq(uint64(1), h.ModelGroup(groupID).Round)
	h.Info(ufmt.Sprintf("Round 1 ran once: escrow %d FOO / %d BAR, protocol_fee %d BAR",
		h.Escrow(h.FooPath), h.Escrow(h.BarPath), h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)))
	println()
}

func keeper2RunsTheNextRound(cur realm) {
	println("[SCENARIO] 4. At the next slot keeper2 quotes again and runs round 2")
	h.SkipToNext(groupID)
	testing.SetRealm(keeper2)

	q := h.Quote(groupID)
	h.Info(ufmt.Sprintf("GetExecutionQuote %s by keeper2", h.Label(groupID)))
	h.Detail("result", ufmt.Sprintf("amountIn %d FOO, expected swap out %d BAR", q.AmountIn, q.SwapOut))

	in, out := h.ExecuteWith(0, cur, groupID, q.AmountIn, q.SwapOut)
	h.Eq(q.AmountIn, in)
	h.Eq(q.SwapOut, out)
	h.Eq(uint64(2), h.ModelGroup(groupID).Round)
	println()
}

func revokedKeeper1IsRejected(cur realm) {
	println("[SCENARIO] 5. keeper1 revoked: it fails with 016 while keeper2 still runs round 3")
	testing.SetRealm(h.AdminRealm)
	h.RevokeKeeper(0, cur, keeper1.Address())

	h.SkipToNext(groupID)
	q := h.Quote(groupID)

	testing.SetRealm(keeper1)
	h.RejectStaleRound(0, cur, groupID, q.AmountIn, q.SwapOut, "[GNOSWAP-ORDER-DCA-016]")

	testing.SetRealm(keeper2)
	h.ExecuteWith(0, cur, groupID, q.AmountIn, q.SwapOut)
	h.Eq(uint64(3), h.ModelGroup(groupID).Round)

	for _, k := range []runtime.Realm{keeper1, keeper2} {
		h.Eq(int64(0), h.BalanceOf(h.FooPath, k.Address()))
		h.Eq(int64(0), h.BalanceOf(h.BarPath, k.Address()))
	}

	h.Info("keeper1 and keeper2 hold 0 FOO and 0 BAR")
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper1
// [INFO] GrantRole DCAKeeperRole to keeper2
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 4000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 4 rounds, execution fee 15 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-4, deposit 10000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 14000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. The round is due; keeper1 and keeper2 quote it
// [INFO] GetExecutionQuote FOO>BAR:60:0 by keeper1
//     result  : amountIn 3500 FOO, expected swap out 3497 BAR, max order fee rate 15 bps, execution fee at most 6 BAR, orders keep at least 3491 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0 by keeper2
//     result  : amountIn 3500 FOO, expected swap out 3497 BAR, max order fee rate 15 bps, execution fee at most 6 BAR, orders keep at least 3491 BAR
//
// [SCENARIO] 2. keeper1's swap runs round 1
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper1
//     input   : expectedAmountIn 3500, amountOutMin 3497
//     round   : 1, sold 3500 FOO, swap out 3497 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3497 BAR before their execution fees, next round at 1234567980
//     escrow  : 10500 FOO, 3497 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 3. keeper2's swap for the same round, in the same block, reverts and moves nothing
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper2
//     input   : expectedAmountIn 3500, amountOutMin 3497
//     group   : round 1, orderAmount 3500 FOO, next round at 1234567980, now 1234567920
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//     state   : unchanged: round 1, escrow 10500 FOO / 3497 BAR, protocol_fee 0 BAR, pending execution fee 0 BAR
// [INFO] Round 1 ran once: escrow 10500 FOO / 3497 BAR, protocol_fee 0 BAR
//
// [SCENARIO] 4. At the next slot keeper2 quotes again and runs round 2
// [INFO] GetExecutionQuote FOO>BAR:60:0 by keeper2
//     result  : amountIn 3500 FOO, expected swap out 3496 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper2
//     input   : expectedAmountIn 3500, amountOutMin 3496
//     round   : 2, sold 3500 FOO, swap out 3496 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3496 BAR before their execution fees, next round at 1234568040
//     escrow  : 7000 FOO, 6993 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 5. keeper1 revoked: it fails with 016 while keeper2 still runs round 3
// [INFO] RevokeRole DCAKeeperRole from keeper1 by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper1
//     input   : expectedAmountIn 3500, amountOutMin 3495
//     group   : round 2, orderAmount 3500 FOO, next round at 1234568040, now 1234568040
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
//     state   : unchanged: round 2, escrow 7000 FOO / 6993 BAR, protocol_fee 0 BAR, pending execution fee 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper2
//     input   : expectedAmountIn 3500, amountOutMin 3495
//     round   : 3, sold 3500 FOO, swap out 3495 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3495 BAR before their execution fees, next round at 1234568100
//     escrow  : 3500 FOO, 10488 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] keeper1 and keeper2 hold 0 FOO and 0 BAR
//
// [SCENARIO] done
