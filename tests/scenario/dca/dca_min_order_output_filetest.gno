// PKGPATH: gno.land/r/demo/main

// DCA order - every order of a round keeps at least one unit of output after
// its own execution fee rate. A round sells its orders together and credits
// each its gross share of the output; it reverts with DCA-024 when the
// smallest order of any fee rate would keep less:
// floor(floor(minAmountPerExecution * outputPerAmount) *
// (10000 - executionFeeRate) / 10000) < max(1, minOrderAmountOut).
// Within one rate a larger order keeps at least as much, so checking the
// smallest order of each rate covers every order: a feeless dust order is not
// held to the rate of a larger order that pays a fee, and a dust order that
// pays a fee is not excused by a larger feeless order.
// GetExecutionQuote reports the smallest order of each rate and the least
// output of them, expectedMinOrderAmountOut; the scenario recomputes it from
// the quote before each round.
// Filetests keep the writes made before an abort, so the revert is the last
// step here; dca_min_order_output_on_node.txtar checks that the round stays
// due and runs once the order leaves.

package main

import (
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	feelessID = h.FooBar(h.Minute)
	feeID     = h.FooBar(h.Hour)
	mixedID   = h.FooBar(h.Day)

	alice, bob, carol, dave, erin, frank = h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave"), h.User("erin"), h.User("frank")
	grace, heidi                         = h.User("grace"), h.User("heidi")

	q128 = u256.Zero().Lsh(u256.One(), 128)
)

func main(cur realm) {
	setup(cur)
	runOneGrossUnitAtRateZero(cur)
	runTwoGrossUnitsAtTheDefaultRate(cur)
	runFeelessDustBesideAFeeOrder(cur)
	rejectDustAtItsOwnFee(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.Info("Setup by admin")
	h.Detail("pool", "FOO/BAR fee 500 at tick 0, liquidity 10000000 in ticks [-10000, 10000]")
	println()
}

func runOneGrossUnitAtRateZero(cur realm) {
	println("[SCENARIO] 1. At rate 0, one gross unit is enough: a 2 FOO order earning 1 BAR per round runs")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 0)

	testing.SetRealm(alice)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1_000, 2)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2, 2)
	h.Eq(int64(0), h.ModelGroup(feelessID).MaxRate())

	for i := 0; i < 2; i++ {
		h.SkipToNext(feelessID)

		r := quoteRound(feelessID, 2, 0)
		h.Eq(int64(1), grossOf(r, 2)) // the 2 FOO order earns one gross unit
		h.Eq(int64(1), netOf(r, 2, 0))

		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, feelessID)
	}

	// The feeless order is paid its whole gross output.
	testing.SetRealm(bob)
	h.Ok(h.Claim(0, cur, bobOrder) >= 2, "bob is paid at least 1 BAR per round")
	h.Eq(int64(0), bobOrder.Fee)
	println()
}

func runTwoGrossUnitsAtTheDefaultRate(cur realm) {
	println("[SCENARIO] 2. At 15 bps, a 3 FOO order earns 2 gross BAR per round and keeps at least 1, so the rounds run")

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 15)

	testing.SetRealm(carol)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Hour, 0, 1_000, 2)

	testing.SetRealm(dave)

	daveOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Hour, 0, 3, 2)
	h.Eq(int64(15), h.ModelGroup(feeID).MaxRate())

	for i := 0; i < 2; i++ {
		h.SkipToNext(feeID)

		r := quoteRound(feeID, 3, 15)
		h.Eq(int64(2), grossOf(r, 3))
		h.Eq(int64(1), netOf(r, 3, 15)) // floor(2 * 9985 / 10000)
		// At this rate a 2 FOO order's single gross unit would keep nothing.
		h.Eq(int64(0), netOf(r, 2, 15))

		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, feeID)
	}

	testing.SetRealm(dave)
	h.Ok(h.Claim(0, cur, daveOrder) >= 2, "dave is paid at least 1 BAR per round")
	h.Eq(int64(15), daveOrder.Rate)
	println()
}

func runFeelessDustBesideAFeeOrder(cur realm) {
	println("[SCENARIO] 3. A feeless 2 FOO order shares a round with a 15 bps order: each is checked at its own rate, so the round runs")

	// erin's order snapshots rate 0: its one gross unit is enough, as in
	// section 1, whatever rate the other orders of the round pay.
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 0)

	testing.SetRealm(erin)

	erinOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Day, 0, 2, 1)
	h.Eq(int64(0), erinOrder.Rate)
	h.Eq(int64(0), h.ModelGroup(mixedID).MaxRate())

	// frank's order joins at 15 bps: the highest rate of the round rises,
	// but erin's order is still checked at rate 0.
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 15)

	testing.SetRealm(frank)

	frankOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Day, 0, 1_000, 1)
	h.Eq(int64(15), frankOrder.Rate)
	h.Eq(int64(15), h.ModelGroup(mixedID).MaxRate())

	h.SkipToNext(mixedID)

	r := quoteRound(mixedID, 2, 15)
	h.Eq(int64(1), grossOf(r, 2))
	h.Eq(int64(1), netOf(r, 2, 0))            // the feeless order keeps its gross unit
	h.Eq(int64(0), netOf(r, 2, r.MaxFeeRate)) // the highest rate would leave it nothing
	h.Eq(int64(1), h.ParseInt(h.Field(r.JSON, "expectedMinOrderAmountOut")))

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, mixedID)

	testing.SetRealm(erin)
	h.Eq(int64(1), h.Claim(0, cur, erinOrder))
	h.Eq(int64(0), erinOrder.Fee)
	println()
}

func rejectDustAtItsOwnFee(cur realm) {
	println("[SCENARIO] 4. A 15 bps 2 FOO order shares a round with a feeless order: its own fee leaves it nothing, so the round reverts with DCA-024")

	// The minute group's orders of section 1 are done; new orders reopen it.
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 0)

	testing.SetRealm(grace)
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1_000, 1)

	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 15)

	testing.SetRealm(heidi)

	heidiOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2, 1)
	h.Eq(int64(15), heidiOrder.Rate)

	h.SkipToNext(feelessID)

	r := quoteRound(feelessID, 2, 15)
	h.Eq(int64(1), grossOf(r, 2))
	h.Eq(int64(0), netOf(r, 2, heidiOrder.Rate)) // floor(1 * 9985 / 10000)
	h.Eq(int64(0), h.ParseInt(h.Field(r.JSON, "expectedMinOrderAmountOut")))

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-024] insufficient output per order", func() { dca.ExecuteGroup(cross(cur), feelessID, 0, 0, 0) })
	h.Info(ufmt.Sprintf("The %d FOO round cannot leave its 2 FOO order 1 BAR after the order's own %d bps rate",
		r.AmountIn, heidiOrder.Rate))
	println()
}

// quoteRound reads the group's quote, checks its smallest order and
// highest fee rate, and prints it with the least output its orders keep.
func quoteRound(groupID string, minAmountPerExecution int64, maxFeeRate int64) h.RoundQuote {
	r := h.Quote(groupID)
	h.Eq(minAmountPerExecution, h.ParseInt(h.Field(r.JSON, "minAmountPerExecution")))
	h.Eq(maxFeeRate, r.MaxFeeRate)

	h.Info("GetExecutionQuote " + h.Label(groupID))
	h.Detail("result", ufmt.Sprintf("amountIn %d FOO, expected swap out %d BAR, minAmountPerExecution %d FOO, maxExecutionFeeRate %d bps, expected order output %d BAR",
		r.AmountIn, r.SwapOut, minAmountPerExecution, r.MaxFeeRate, r.OrderOut))
	h.Detail("smallest", ufmt.Sprintf("%d FOO earns %d BAR gross; the smallest order of each rate keeps at least %s BAR",
		minAmountPerExecution, grossOf(r, minAmountPerExecution), h.Field(r.JSON, "expectedMinOrderAmountOut")))

	return r
}

// grossOf is the gross output the round credits an order selling ape:
// floor(ape * floor(swapOut * 2^128 / amountIn) / 2^128).
func grossOf(r h.RoundQuote, ape int64) int64 {
	delta := u256.MulDiv(u256.NewUint(uint64(r.SwapOut)), q128, u256.NewUint(uint64(r.AmountIn)))
	return int64(u256.MulDiv(delta, u256.NewUint(uint64(ape)), q128).Uint64())
}

// netOf is the output an order selling ape at rate keeps at least, the
// amount the round checks: floor(gross * (10000 - rate) / 10000).
func netOf(r h.RoundQuote, ape int64, rate int64) int64 {
	return grossOf(r, ape) * (10000 - rate) / 10000
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] Setup by admin
//     pool    : FOO/BAR fee 500 at tick 0, liquidity 10000000 in ticks [-10000, 10000]
//
// [SCENARIO] 1. At rate 0, one gross unit is enough: a 2 FOO order earning 1 BAR per round runs
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds, execution fee 0 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-2, deposit 2000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 2000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2 FOO per round, 2 rounds, execution fee 0 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 4 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 2004 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : amountIn 1002 FOO, expected swap out 1000 BAR, minAmountPerExecution 2 FOO, maxExecutionFeeRate 0 bps, expected order output 1000 BAR
//     smallest: 2 FOO earns 1 BAR gross; the smallest order of each rate keeps at least 1 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1002, amountOutMin 1000
//     round   : 1, sold 1002 FOO, swap out 1000 BAR, max order fee rate 0 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1000 BAR before their execution fees, next round at 1234567980
//     escrow  : 1002 FOO, 1000 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : amountIn 1002 FOO, expected swap out 1000 BAR, minAmountPerExecution 2 FOO, maxExecutionFeeRate 0 bps, expected order output 1000 BAR
//     smallest: 2 FOO earns 1 BAR gross; the smallest order of each rate keeps at least 1 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1002, amountOutMin 1000
//     round   : 2, sold 1002 FOO, swap out 1000 BAR, max order fee rate 0 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1000 BAR before their execution fees, next round at 1234568040
//     escrow  : 0 FOO, 2000 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 3 BAR to bob, 3 BAR claimed in total, execution fee 0 BAR at 0 bps, completed
//     escrow  : 0 FOO, 1997 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. At 15 bps, a 3 FOO order earns 2 gross BAR per round and keeps at least 1, so the rounds run
// [INFO] SetExecutionFeeRate 15 bps
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 1000 FOO per round, 2 rounds, execution fee 15 bps
//     order   : #3 in FOO>BAR:3600:0, rounds 1-2, deposit 2000 FOO, next round at 1234569600
//     logs    : rounds 1-2
//     escrow  : 2000 FOO, 1997 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 3 FOO per round, 2 rounds, execution fee 15 bps
//     order   : #4 in FOO>BAR:3600:0, rounds 1-2, deposit 6 FOO, next round at 1234569600
//     logs    : rounds 1-2
//     escrow  : 2006 FOO, 1997 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:3600:0
//     result  : amountIn 1003 FOO, expected swap out 1001 BAR, minAmountPerExecution 3 FOO, maxExecutionFeeRate 15 bps, expected order output 999 BAR
//     smallest: 3 FOO earns 2 BAR gross; the smallest order of each rate keeps at least 1 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 1003, amountOutMin 1001
//     round   : 1, sold 1003 FOO, swap out 1001 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1001 BAR before their execution fees, next round at 1234573200
//     escrow  : 1003 FOO, 2998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:3600:0
//     result  : amountIn 1003 FOO, expected swap out 1001 BAR, minAmountPerExecution 3 FOO, maxExecutionFeeRate 15 bps, expected order output 999 BAR
//     smallest: 3 FOO earns 2 BAR gross; the smallest order of each rate keeps at least 1 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 1003, amountOutMin 1001
//     round   : 2, sold 1003 FOO, swap out 1001 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1001 BAR before their execution fees, next round at 1234576800
//     escrow  : 0 FOO, 3999 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #4 by dave
//     paid    : 5 BAR to dave, 5 BAR claimed in total, execution fee 0 BAR at 15 bps, completed
//     escrow  : 0 FOO, 3994 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 3. A feeless 2 FOO order shares a round with a 15 bps order: each is checked at its own rate, so the round runs
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] CreateOrder by erin
//     input   : FOO -> BAR, interval 86400s, slot offset 0, 2 FOO per round, 1 rounds, execution fee 0 bps
//     order   : #5 in FOO>BAR:86400:0, rounds 1, deposit 2 FOO, next round at 1234656000
//     logs    : rounds 1
//     escrow  : 2 FOO, 3994 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetExecutionFeeRate 15 bps
// [INFO] CreateOrder by frank
//     input   : FOO -> BAR, interval 86400s, slot offset 0, 1000 FOO per round, 1 rounds, execution fee 15 bps
//     order   : #6 in FOO>BAR:86400:0, rounds 1, deposit 1000 FOO, next round at 1234656000
//     logs    : rounds 1
//     escrow  : 1002 FOO, 3994 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:86400:0
//     result  : amountIn 1002 FOO, expected swap out 1000 BAR, minAmountPerExecution 2 FOO, maxExecutionFeeRate 15 bps, expected order output 998 BAR
//     smallest: 2 FOO earns 1 BAR gross; the smallest order of each rate keeps at least 1 BAR
// [INFO] ExecuteGroup FOO>BAR:86400:0 by keeper
//     input   : expectedAmountIn 1002, amountOutMin 1000
//     round   : 1, sold 1002 FOO, swap out 1000 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1000 BAR before their execution fees, next round at 1234742400
//     escrow  : 0 FOO, 4994 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #5 by erin
//     paid    : 1 BAR to erin, 1 BAR claimed in total, execution fee 0 BAR at 0 bps, completed
//     escrow  : 0 FOO, 4993 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 4. A 15 bps 2 FOO order shares a round with a feeless order: its own fee leaves it nothing, so the round reverts with DCA-024
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] CreateOrder by grace
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds, execution fee 0 bps
//     order   : #7 in FOO>BAR:60:0, rounds 3, deposit 1000 FOO, next round at 1234656000
//     logs    : rounds 3
//     escrow  : 1000 FOO, 4993 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetExecutionFeeRate 15 bps
// [INFO] CreateOrder by heidi
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2 FOO per round, 1 rounds, execution fee 15 bps
//     order   : #8 in FOO>BAR:60:0, rounds 3, deposit 2 FOO, next round at 1234656000
//     logs    : rounds 3
//     escrow  : 1002 FOO, 4993 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     result  : amountIn 1002 FOO, expected swap out 1000 BAR, minAmountPerExecution 2 FOO, maxExecutionFeeRate 15 bps, expected order output 998 BAR
//     smallest: 2 FOO earns 1 BAR gross; the smallest order of each rate keeps at least 0 BAR
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-024] insufficient output per order"
// [INFO] The 1002 FOO round cannot leave its 2 FOO order 1 BAR after the order's own 15 bps rate
//
// [SCENARIO] done
