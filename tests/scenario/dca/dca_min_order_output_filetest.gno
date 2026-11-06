// PKGPATH: gno.land/r/demo/main

// DCA order - every order of a round receives at least one unit of output.
// A round sells its orders together, and each order is credited its share
// of the output; a round that would credit its smallest order nothing is
// treated as lacking liquidity and reverts with DCA-034.
// GetExecutionQuote reports that smallest order as minAmountPerExecution.
// Filetests keep the writes made before an abort, so the revert is the last
// step here; dca_min_order_output_on_node.txtar checks that the round stays
// due and runs once the order leaves.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob, carol    = h.User("alice"), h.User("bob"), h.User("carol")
	aliceOrder, bobOrder *h.Order
)

func main(cur realm) {
	setup(cur)
	runRoundsPayingTheSmallestOrderOneUnit(cur)
	rejectRoundPayingNothingToAnOrder(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.Info("Setup by admin")
	h.Detail("pool", "FOO/BAR fee 500 at tick 0, liquidity 10000000 in ticks [-10000, 10000]")
	println()
}

func runRoundsPayingTheSmallestOrderOneUnit(cur realm) {
	println("[SCENARIO] 1. Near 1:1, a 2 FOO order receives at least 1 BAR per round, so the rounds run")

	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1_000, 3)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2, 2)

	for i := 0; i < 2; i++ {
		h.SkipToNext(groupID)

		r := h.Quote(groupID)
		h.Eq("2", h.Field(r.JSON, "minAmountPerExecution"))
		printQuote(r.JSON)

		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)
	}

	testing.SetRealm(bob)
	h.Ok(h.Claim(0, cur, bobOrder) >= 2, "bob is credited at least 1 BAR per round")
	h.Ok(dca.GetClaimableAmount(aliceOrder.ID) >= 2, "alice is credited output")
	h.CheckAll()
	println()
}

func rejectRoundPayingNothingToAnOrder(cur realm) {
	println("[SCENARIO] 2. A 1 FOO order joins: it would receive 0 BAR, so the round reverts with DCA-034")

	testing.SetRealm(carol)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1, 1)

	h.SkipToNext(groupID)

	r := h.Quote(groupID)
	h.Eq("1", h.Field(r.JSON, "minAmountPerExecution"))
	printQuote(r.JSON)

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-034] insufficient output per order", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	h.Info(ufmt.Sprintf("The %s FOO round cannot pay its 1 FOO order", h.Field(r.JSON, "amountIn")))
	println()
}

func printQuote(quote string) {
	h.Info("GetExecutionQuote " + h.Label(groupID))
	h.Detail(
		"result",
		"amountIn "+h.Field(quote, "amountIn")+" FOO, minAmountPerExecution "+h.Field(quote, "minAmountPerExecution")+
			" FOO, expected order output "+h.Field(quote, "expectedOrderAmountOut")+" BAR",
	)
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] Setup by admin
//     pool    : FOO/BAR fee 500 at tick 0, liquidity 10000000 in ticks [-10000, 10000]
//
// [SCENARIO] 1. Near 1:1, a 2 FOO order receives at least 1 BAR per round, so the rounds run
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 4 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 3004 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : amountIn 1002 FOO, minAmountPerExecution 2 FOO, expected order output 998 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1002, amountOutMin 999
//     round   : 1, sold 1002 FOO, swap out 999 BAR, router fee 1 BAR, execution fee 1 BAR
//     orders  : receive 998 BAR, next round at 1234567980
//     escrow  : 2002 FOO, 998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : amountIn 1002 FOO, minAmountPerExecution 2 FOO, expected order output 998 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1002, amountOutMin 999
//     round   : 2, sold 1002 FOO, swap out 999 BAR, router fee 1 BAR, execution fee 1 BAR
//     orders  : receive 998 BAR, next round at 1234568040
//     escrow  : 1000 FOO, 1996 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 3 BAR to bob, 3 BAR claimed in total, completed
//     escrow  : 1000 FOO, 1993 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. A 1 FOO order joins: it would receive 0 BAR, so the round reverts with DCA-034
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1 FOO per round, 1 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 3, deposit 1 FOO, next round at 1234568040
//     logs    : rounds 3
//     escrow  : 1001 FOO, 1993 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : amountIn 1001 FOO, minAmountPerExecution 1 FOO, expected order output 997 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-034] insufficient output per order"
// [INFO] The 1001 FOO round cannot pay its 1 FOO order
//
// [SCENARIO] done
