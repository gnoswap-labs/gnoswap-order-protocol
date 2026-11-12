// PKGPATH: gno.land/r/demo/main

// DCA order - ExecuteGroup when no pool can fill the round. With two pools
// of the pair (both quoted), an empty or too-thin pool set fails with
// [GNOSWAP-ORDER-DCA-017] before any write: escrow, round, schedule, and
// logs stay intact, and the round runs once a pool can fill it.
// The pair price limit (5% below the pools' price) bounds the ticks each quote
// walks, so empty pools are quoted, cheaply, instead of walking every tick.
// A pair with a single pool is not quoted: its pool swap reverts mid-round.
// A chain reverts that whole transaction (see
// tests/integration/testdata/dca_revert_atomicity.txtar), but filetest
// revive keeps the writes made before the abort, so it is not exercised here.

package main

import (
	"strings"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice = h.User("alice")
	order *h.Order
)

func main(cur realm) {
	setup(cur)
	rejectRoundWithEmptyPools(cur)
	rejectRoundWithThinPools(cur)
	runRoundWithDeepPool(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.SetupFaucet(0, cur)
	h.GrantKeeper(0, cur, h.KeeperAddr)
	h.CreatePool(0, cur, h.Fee500)
	h.CreatePool(0, cur, h.Fee3000)
	h.Info("CreatePool FOO/BAR by admin")
	h.Detail("pools", "fee 500 and fee 3000 at tick 0, no liquidity")
	h.SetTickZeroPriceLimits(0, cur, 500)
	h.SetExecutionFeeRate(0, cur, 30)
	println()
}

func rejectRoundWithEmptyPools(cur realm) {
	println("[SCENARIO] 1. Two empty FOO/BAR pools: orders are accepted (a pool exists)")

	testing.SetRealm(alice)

	order = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 50_000, 3)
	h.SkipToNext(groupID)

	quote := dca.GetExecutionQuote(groupID)
	h.Eq("", h.Field(quote, "selectedPool"))
	h.Eq("0", h.Field(quote, "expectedAmountOut"))
	h.Ok(strings.Count(quote, `"eligible":false`) == 2, quote)
	h.Ok(strings.Count(quote, `"ineligibleCode":"partial_fill"`) == 2, quote)
	printQuote(quote)

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-017] no eligible pool", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	h.Eq(int64(150_000), h.Escrow(h.FooPath))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10))) // still due
	h.CheckAll()
	h.Info(ufmt.Sprintf("The round stays due with %d FOO in escrow", h.Escrow(h.FooPath)))
	println()
}

func rejectRoundWithThinPools(cur realm) {
	println("[SCENARIO] 2. Thin liquidity in both pools: still 017, nothing changes")
	testing.SetRealm(h.AdminRealm)
	h.Mint(0, cur, h.Fee500, "1000", -100, 100)
	h.Mint(0, cur, h.Fee3000, "1000", -120, 120)
	h.Info("Mint by admin")
	h.Detail("fee 500", "liquidity 1000 in ticks [-100, 100]")
	h.Detail("fee 3000", "liquidity 1000 in ticks [-120, 120]")

	quote := dca.GetExecutionQuote(groupID)
	h.Ok(strings.Count(quote, "of 50000 input") == 2, quote) // both pools consume part only
	printQuote(quote)
	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	h.CheckAll()
	println()
}

func runRoundWithDeepPool(cur realm) {
	println("[SCENARIO] 3. Deep liquidity in the 3000 pool: the round runs there with exact amounts")
	testing.SetRealm(h.AdminRealm)
	h.Mint(0, cur, h.Fee3000, "10000000", -12000, 12000)
	h.Info("Mint by admin")
	h.Detail("fee 3000", "liquidity 10000000 in ticks [-12000, 12000]")

	r := h.Quote(groupID)
	h.Eq(h.Fee3000, r.PoolFee)
	h.Ok(strings.Contains(r.JSON, `"ineligibleReason":"quote consumed`), r.JSON) // the 500 pool stays thin
	printQuote(r.JSON)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Cancel(0, cur, order)
	h.Eq(int64(50_000), order.Refunded)
	println()
}

// printQuote prints the selected pool and expected output of a quote,
// and the quote itself, which lists every pool's eligibility.
func printQuote(quote string) {
	h.Info("GetExecutionQuote " + h.Label(groupID))
	h.Detail("result", "selected pool \""+h.Field(quote, "selectedPool")+"\", expected output "+h.Field(quote, "expectedAmountOut")+" BAR")
	h.Detail("quote", quote)
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreatePool FOO/BAR by admin
//     pools   : fee 500 and fee 3000 at tick 0, no liquidity
// [INFO] SetPairPriceLimit FOO/BAR both ways by admin: 500 bps below the tick-0 rate
// [INFO] SetExecutionFeeRate 30 bps
//
// [SCENARIO] 1. Two empty FOO/BAR pools: orders are accepted (a pool exists)
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 50000 FOO per round, 3 rounds, execution fee 30 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 150000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 150000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : selected pool "", expected output 0 BAR
//     quote   : {"groupId":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0","inputToken":"gno.land/r/onbloc/foo.FOO","outputToken":"gno.land/r/onbloc/bar.BAR","amountIn":"50000","minAmountPerExecution":"50000","executable":true,"selectedPool":"","expectedAmountOut":"0","executionFeeRate":"30","maxExecutionFeeRate":"30","expectedExecutionFeeAmount":"0","expectedOrderAmountOut":"0","expectedMinOrderAmountOut":"0","minAmountsByExecutionFeeRate":[{"executionFeeRate":"30","minAmountPerExecution":"50000","expectedOrderAmountOut":"0"}],"minOutputPerInputX128":"323268248574891540290205877060179800883","priceLimitUpdatedAt":"1234567890","candidates":[{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500","eligible":false,"ineligibleCode":"partial_fill","ineligibleReason":"quote consumed 0 of 50000 input","amountOut":"0"},{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000","eligible":false,"ineligibleCode":"partial_fill","ineligibleReason":"quote consumed 0 of 50000 input","amountOut":"0"}]}
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017] no eligible pool"
// [INFO] The round stays due with 150000 FOO in escrow
//
// [SCENARIO] 2. Thin liquidity in both pools: still 017, nothing changes
// [INFO] Mint by admin
//     fee 500 : liquidity 1000 in ticks [-100, 100]
//     fee 3000: liquidity 1000 in ticks [-120, 120]
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : selected pool "", expected output 0 BAR
//     quote   : {"groupId":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0","inputToken":"gno.land/r/onbloc/foo.FOO","outputToken":"gno.land/r/onbloc/bar.BAR","amountIn":"50000","minAmountPerExecution":"50000","executable":true,"selectedPool":"","expectedAmountOut":"0","executionFeeRate":"30","maxExecutionFeeRate":"30","expectedExecutionFeeAmount":"0","expectedOrderAmountOut":"0","expectedMinOrderAmountOut":"0","minAmountsByExecutionFeeRate":[{"executionFeeRate":"30","minAmountPerExecution":"50000","expectedOrderAmountOut":"0"}],"minOutputPerInputX128":"323268248574891540290205877060179800883","priceLimitUpdatedAt":"1234567890","candidates":[{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500","eligible":false,"ineligibleCode":"partial_fill","ineligibleReason":"quote consumed 1007 of 50000 input","amountOut":"0"},{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000","eligible":false,"ineligibleCode":"partial_fill","ineligibleReason":"quote consumed 1011 of 50000 input","amountOut":"0"}]}
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
//
// [SCENARIO] 3. Deep liquidity in the 3000 pool: the round runs there with exact amounts
// [INFO] Mint by admin
//     fee 3000: liquidity 10000000 in ticks [-12000, 12000]
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : selected pool "gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000", expected output 49738 BAR
//     quote   : {"groupId":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0","inputToken":"gno.land/r/onbloc/foo.FOO","outputToken":"gno.land/r/onbloc/bar.BAR","amountIn":"50000","minAmountPerExecution":"50000","executable":true,"selectedPool":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000","expectedAmountOut":"49738","executionFeeRate":"30","maxExecutionFeeRate":"30","expectedExecutionFeeAmount":"150","expectedOrderAmountOut":"49588","expectedMinOrderAmountOut":"49587","minAmountsByExecutionFeeRate":[{"executionFeeRate":"30","minAmountPerExecution":"50000","expectedOrderAmountOut":"49587"}],"minOutputPerInputX128":"323268248574891540290205877060179800883","priceLimitUpdatedAt":"1234567890","candidates":[{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500","eligible":false,"ineligibleCode":"partial_fill","ineligibleReason":"quote consumed 1007 of 50000 input","amountOut":"0"},{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000","eligible":true,"ineligibleCode":"","ineligibleReason":"","amountOut":"49738"}]}
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49738
//     round   : 1, sold 50000 FOO, swap out 49738 BAR, max order fee rate 30 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 49738 BAR before their execution fees, next round at 1234567980
//     escrow  : 100000 FOO, 49738 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49517
//     round   : 2, sold 50000 FOO, swap out 49517 BAR, max order fee rate 30 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 49517 BAR before their execution fees, next round at 1234568040
//     escrow  : 50000 FOO, 99255 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #1 by alice
//     refund  : 50000 FOO
//     paid    : 98957 BAR to alice, 98957 BAR claimed in total, execution fee 297 BAR at 30 bps, completed
//     escrow  : 0 FOO, 298 BAR, pending execution fee 0 FOO / 297 BAR
//
// [SCENARIO] done
