// PKGPATH: gno.land/r/demo/main

// DCA order - execution fee on payouts. CreateOrder snapshots the
// configured execution fee rate on the order. A round charges no fee: it
// credits the whole pool output to the group's accumulator. Each payout
// (Claim here) charges the order's own snapshotted rate on its lifetime
// gross output, floor((paidGross + gross) * rate / 10000) less the fee
// already charged, pays the rest to the owner, and holds the fee as
// pending in the output token. The next round of that output token
// forwards the pending fee to protocol_fee, and so does the permissionless
// CollectPendingExecutionFee; while GnoSwap protocol fee collection is
// halted both keep it pending. The keeper earns nothing, and a later
// SetExecutionFeeRate does not change the order's rate.

package main

import (
	"strconv"
	"strings"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/dca/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/halt/v1"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/order/whitelist"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500           uint32 = 500
	maxApprove       int64  = 9223372036854775806
	minute           int64  = 60
	executionFeeRate int64  = 100 // 1%
)

var t = &testing.T{}

var (
	adminAddr, _       = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm         = testing.NewUserRealm(adminAddr)
	poolAddr, _        = access.GetAddress(prbac.ROLE_POOL.String())
	protocolFeeAddr, _ = access.GetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	lpAddr             = testutils.TestAddress("lp")
	lpRealm            = testing.NewUserRealm(lpAddr)
	aliceAddr          = testutils.TestAddress("alice")
	aliceRealm         = testing.NewUserRealm(aliceAddr)
	keeperAddr         = testutils.TestAddress("keeper")
	keeperRealm        = testing.NewUserRealm(keeperAddr)
	fooPath            = "gno.land/r/onbloc/foo.FOO"
	barPath            = "gno.land/r/onbloc/bar.BAR"
	groupID            = fooPath + ":" + barPath + ":60:0"
	q128               = u256.Zero().Lsh(u256.One(), 128)
)

var (
	orderID      uint64
	quote        string
	pfStart      int64 // protocol_fee BAR balance before the first round
	keeperFoo    int64
	keeperBar    int64
	swapOutTotal int64 // pool output of every round, all credited
	grossTotal   int64 // gross output paid out by the claims
	feeTotal     int64 // execution fee charged by the claims
	netTotal     int64 // output paid to alice
	forwardTotal int64 // execution fee received by protocol_fee
)

func main(cur realm) {
	setup(cur)
	setExecutionFeeRate(cur)
	createOrderAndQuote(cur)
	creditWholeSwapOutput(cur)
	chargeFeeOnClaim(cur)
	forwardPendingByRound(cur)
	keepFeePendingWhileHalted(cur)
	forwardPendingByCollect(cur)
	keepSnapshottedRate(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper")

	setupPoolAndLiquidity(cur)
	info("CreatePool BAR/FOO fee 500 at tick 0 by admin")
	detail("mint", "lp adds 10000000 FOO and 10000000 BAR in ticks [-10000, 10000]")
	println()
}

func setExecutionFeeRate(cur realm) {
	println("[SCENARIO] 1. Only admin or governance sets a valid execution fee rate")
	// The fee is 15 bps by default, at most 10%.
	eq(int64(15), dca.GetConfig().ExecutionFeeRate())
	eq(int64(1_000), pdca.MaxExecutionFeeRate)
	info(ufmt.Sprintf("Default execution fee rate is %d bps, at most %d bps", dca.GetConfig().ExecutionFeeRate(), pdca.MaxExecutionFeeRate))
	testing.SetRealm(keeperRealm)
	aborts(cur, "unauthorized", func() { dca.SetExecutionFeeRate(cross(cur), executionFeeRate) })
	testing.SetRealm(adminRealm)
	eq(int64(15), dca.GetConfig().ExecutionFeeRate())
	aborts(cur, "[GNOSWAP-ORDER-DCA-018]", func() { dca.SetExecutionFeeRate(cross(cur), 1_001) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-018]", func() { dca.SetExecutionFeeRate(cross(cur), -1) })
	dca.SetExecutionFeeRate(cross(cur), pdca.MaxExecutionFeeRate)
	eq(pdca.MaxExecutionFeeRate, dca.GetConfig().ExecutionFeeRate())
	printExecutionFeeRate()
	dca.SetExecutionFeeRate(cross(cur), executionFeeRate)
	eq(executionFeeRate, dca.GetConfig().ExecutionFeeRate())
	printExecutionFeeRate()
	println()
}

func createOrderAndQuote(cur realm) {
	println("[SCENARIO] 2. Alice creates a 3-round order at 100 bps; the quote bounds the fee")
	foo.Transfer(cross(cur), aliceAddr, 30_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 30_000)
	orderID = dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 3)

	// The order snapshots the rate in effect at creation; the quote's
	// maximum rate is the highest rate of the orders the next round sells.
	order := mustOrder(orderID)
	eq(executionFeeRate, order.ExecutionFeeRate())
	eq(executionFeeRate, parseInt(field(dca.GetExecutionQuote(groupID), "executionFeeRate")))
	eq("0", order.ClaimedAmount().ToString())
	eq("0", order.ExecutionFeeAmount().ToString())

	info("CreateOrder by alice")
	detail("input", "FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 3 rounds")
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, deposit 30000 FOO, escrow %d FOO, execution fee rate %d bps, quote rate %d bps",
		orderID, foo.BalanceOf(dca.Address()), order.ExecutionFeeRate(), parseInt(field(dca.GetExecutionQuote(groupID), "executionFeeRate"))))

	skipToSlot(groupID)

	quote = dca.GetExecutionQuote(groupID)
	swapOut := parseInt(field(quote, "expectedAmountOut"))
	orderOut := swapOut * (pdca.BasisPointDenominator - executionFeeRate) / pdca.BasisPointDenominator
	eq(executionFeeRate, parseInt(field(quote, "executionFeeRate")))
	eq(orderOut, parseInt(field(quote, "expectedOrderAmountOut")))
	eq(swapOut-orderOut, parseInt(field(quote, "expectedExecutionFeeAmount")))
	info("GetExecutionQuote FOO>BAR:60:0")
	detail("round", "sells "+field(quote, "amountIn")+" FOO, swap out "+field(quote, "expectedAmountOut")+" BAR")
	detail("pool", field(quote, "selectedPool"))
	detail("fee", "max order rate "+field(quote, "executionFeeRate")+" bps, at most "+field(quote, "expectedExecutionFeeAmount")+" BAR")
	detail("orders", "keep at least "+field(quote, "expectedOrderAmountOut")+" BAR")
	println()
}

func creditWholeSwapOutput(cur realm) {
	println("[SCENARIO] 3. Round 1 charges no fee and credits the whole swap output")
	// The quote and the round run in the same block, so they match exactly.
	swapOut1 := parseInt(field(quote, "expectedAmountOut"))

	testing.SetRealm(keeperRealm)

	pfStart = bar.BalanceOf(protocolFeeAddr)
	keeperFoo = foo.BalanceOf(keeperAddr)
	keeperBar = bar.BalanceOf(keeperAddr)

	in1, out1 := executeGroup(cur, parseInt(field(quote, "amountIn")), swapOut1)
	swapOutTotal += out1

	eq(int64(10_000), in1)
	eq(swapOut1, out1)
	eq(swapOut1, bar.BalanceOf(dca.Address()))
	// No fee is charged by the round, so nothing reaches protocol_fee.
	eq(pfStart, bar.BalanceOf(protocolFeeAddr))
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	checkKeeperEarnsNothing()

	gross := accruedGross(orderID)
	fee := feeOf(gross, executionFeeRate)
	ok(gross <= out1 && out1-gross <= 1, "the order accrues the whole round output minus rounding dust")
	eq(gross-fee, dca.GetClaimableAmount(orderID))

	info(ufmt.Sprintf("Round 1: swap out %d BAR, all credited; protocol_fee received 0 BAR", out1))
	detail("order", ufmt.Sprintf("#%d accrued %d BAR gross, claimable %d BAR net of its %d BAR fee", orderID, gross, gross-fee, fee))
	println()
}

func chargeFeeOnClaim(cur realm) {
	println("[SCENARIO] 4. Alice's claim charges her order's 1% and holds it pending")
	claim(cur)
	// A payout never calls protocol_fee.
	eq(pfStart, bar.BalanceOf(protocolFeeAddr))
	println()
}

func forwardPendingByRound(cur realm) {
	println("[SCENARIO] 5. Round 2 forwards the pending BAR fee to protocol_fee")
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)

	pending := dca.GetPendingExecutionFeeAmount(barPath)
	ok(pending > 0, "the claim left a pending fee")

	escrow := bar.BalanceOf(dca.Address())
	pfBefore := bar.BalanceOf(protocolFeeAddr)

	_, out2 := executeGroup(cur, 0, 0)
	swapOutTotal += out2
	forwardTotal += pending
	eq(pfBefore+pending, bar.BalanceOf(protocolFeeAddr))
	eq(escrow+out2-pending, bar.BalanceOf(dca.Address()))
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	checkKeeperEarnsNothing()
	info(ufmt.Sprintf("Round 2: swap out %d BAR, all credited; forwarded the %d BAR pending fee", out2, pending))
	println()
}

func keepFeePendingWhileHalted(cur realm) {
	println("[SCENARIO] 6. While collection is halted, round 3 and the collector keep the fee pending")
	testing.SetRealm(adminRealm)
	halt.SetOperationStatus(cross(cur), halt.OpTypeProtocolFee, true)
	info("GnoSwap protocol fee halt true by admin")

	// Claims keep working: the fee is only held.
	claim(cur)

	pending := dca.GetPendingExecutionFeeAmount(barPath)

	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)

	pfBefore := bar.BalanceOf(protocolFeeAddr)
	escrow := bar.BalanceOf(dca.Address())
	_, out3 := executeGroup(cur, 0, 0)
	swapOutTotal += out3

	eq(pending, dca.GetPendingExecutionFeeAmount(barPath))
	eq(pfBefore, bar.BalanceOf(protocolFeeAddr))
	eq(escrow+out3, bar.BalanceOf(dca.Address()))
	checkKeeperEarnsNothing()
	info(ufmt.Sprintf("Round 3: swap out %d BAR, all credited; the %d BAR fee stays pending", out3, pending))

	testing.SetRealm(aliceRealm)

	forwarded, left := dca.CollectPendingExecutionFee(cross(cur), barPath)
	eq(int64(0), forwarded)
	eq(pending, left)
	eq(pfBefore, bar.BalanceOf(protocolFeeAddr))
	info("CollectPendingExecutionFee BAR by alice")
	detail("fee", ufmt.Sprintf("forwarded %d BAR, pending %d BAR", forwarded, left))
	println()
}

func forwardPendingByCollect(cur realm) {
	println("[SCENARIO] 7. After the resume anyone forwards the pending fee; the caller earns nothing")
	testing.SetRealm(adminRealm)
	halt.SetOperationStatus(cross(cur), halt.OpTypeProtocolFee, false)
	info("GnoSwap protocol fee halt false by admin")

	pending := dca.GetPendingExecutionFeeAmount(barPath)
	pfBefore := bar.BalanceOf(protocolFeeAddr)
	escrow := bar.BalanceOf(dca.Address())

	testing.SetRealm(keeperRealm)

	forwarded, left := dca.CollectPendingExecutionFee(cross(cur), barPath)
	forwardTotal += forwarded
	eq(pending, forwarded)
	eq(int64(0), left)
	eq(pfBefore+pending, bar.BalanceOf(protocolFeeAddr))
	eq(escrow-pending, bar.BalanceOf(dca.Address()))
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	checkKeeperEarnsNothing()
	info("CollectPendingExecutionFee BAR by keeper")
	detail("fee", ufmt.Sprintf("forwarded %d BAR, pending %d BAR", forwarded, left))

	// Nothing is left to forward.
	forwarded, left = dca.CollectPendingExecutionFee(cross(cur), barPath)
	eq(int64(0), forwarded)
	eq(int64(0), left)
	eq(pfBefore+pending, bar.BalanceOf(protocolFeeAddr))
	println()
}

func keepSnapshottedRate(cur realm) {
	println("[SCENARIO] 8. Setting the rate to 0 leaves the order at 1%; the last claim completes it")
	testing.SetRealm(adminRealm)
	dca.SetExecutionFeeRate(cross(cur), 0)
	printExecutionFeeRate()
	eq(executionFeeRate, mustOrder(orderID).ExecutionFeeRate())
	// No round is left to sell the order, so the quote reports no rate.
	eq(int64(0), parseInt(field(dca.GetExecutionQuote(groupID), "executionFeeRate")))

	claim(cur)
	ok(!dca.ExistsOrder(orderID), "completed order is deleted")

	// The lifetime fee is exactly 1% of the lifetime gross output, whatever
	// the claims' split.
	eq(feeOf(grossTotal, executionFeeRate), feeTotal)
	eq(grossTotal-feeTotal, netTotal)
	ok(grossTotal <= swapOutTotal && swapOutTotal-grossTotal <= 3, "alice is paid every round output minus rounding dust")

	pending := dca.GetPendingExecutionFeeAmount(barPath)

	testing.SetRealm(keeperRealm)

	forwarded, left := dca.CollectPendingExecutionFee(cross(cur), barPath)
	forwardTotal += forwarded
	eq(pending, forwarded)
	eq(int64(0), left)
	info("CollectPendingExecutionFee BAR by keeper")
	detail("fee", ufmt.Sprintf("forwarded %d BAR, pending %d BAR", forwarded, left))

	eq(feeTotal, forwardTotal)
	eq(feeTotal, bar.BalanceOf(protocolFeeAddr)-pfStart)
	eq(swapOutTotal-grossTotal, bar.BalanceOf(dca.Address()))
	eq(int64(0), foo.BalanceOf(dca.Address()))
	checkKeeperEarnsNothing()
	info(ufmt.Sprintf("Rounds credited %d BAR; alice was paid %d BAR, protocol_fee received %d BAR, %d BAR dust stays in escrow",
		swapOutTotal, netTotal, feeTotal, bar.BalanceOf(dca.Address())))
	println()
}

// claim claims alice's order as alice and checks the payout against the
// cumulative fee formula at the order's snapshotted rate.
func claim(cur realm) {
	before := mustOrder(orderID)
	rate := before.ExecutionFeeRate()
	paidGross := int64(before.ClaimedAmount().Uint64()) + int64(before.ExecutionFeeAmount().Uint64())
	gross := accruedGross(orderID)
	fee := feeOf(paidGross+gross, rate) - feeOf(paidGross, rate)
	net := gross - fee
	eq(net, dca.GetClaimableAmount(orderID))

	pending := dca.GetPendingExecutionFeeAmount(barPath)
	pfBefore := bar.BalanceOf(protocolFeeAddr)
	aliceBefore := bar.BalanceOf(aliceAddr)
	escrow := bar.BalanceOf(dca.Address())

	testing.SetRealm(aliceRealm)

	claimed := dca.Claim(cross(cur), orderID)
	grossTotal += gross
	feeTotal += fee
	netTotal += net

	eq(net, claimed)
	eq(aliceBefore+net, bar.BalanceOf(aliceAddr))
	eq(escrow-net, bar.BalanceOf(dca.Address()))
	eq(pending+fee, dca.GetPendingExecutionFeeAmount(barPath))
	eq(pfBefore, bar.BalanceOf(protocolFeeAddr))

	if dca.ExistsOrder(orderID) {
		after := mustOrder(orderID)
		eq(netTotal, int64(after.ClaimedAmount().Uint64()))
		eq(feeTotal, int64(after.ExecutionFeeAmount().Uint64()))
		eq(int64(0), dca.GetClaimableAmount(orderID))
	}

	info(ufmt.Sprintf("Claim order #%d by alice", orderID))
	detail("paid", ufmt.Sprintf("%d BAR of %d BAR gross, execution fee %d BAR at %d bps", net, gross, fee, rate))
	detail("total", ufmt.Sprintf("claimed %d BAR, execution fee %d BAR, pending execution fee %d BAR",
		netTotal, feeTotal, dca.GetPendingExecutionFeeAmount(barPath)))
}

// accruedGross is the order's output since its last payout, before its
// execution fee: amountPerExecution * (accumulator - debt) / 2^128.
func accruedGross(id uint64) int64 {
	order := mustOrder(id)
	diff := u256.Zero().Sub(mustGroup().AccumulatedOutputPerAmountX128(), order.DebtX128())

	return int64(u256.MulDiv(diff, u256.NewUint(uint64(order.AmountPerExecution())), q128).Uint64())
}

// feeOf is floor(amount * rate / 10000).
func feeOf(amount int64, rate int64) int64 {
	return amount * rate / pdca.BasisPointDenominator
}

// checkKeeperEarnsNothing checks that the keeper's FOO and BAR never move.
func checkKeeperEarnsNothing() {
	eq(keeperFoo, foo.BalanceOf(keeperAddr))
	eq(keeperBar, bar.BalanceOf(keeperAddr))
}

// executeGroup runs the group's next round as the keeper and prints it.
func executeGroup(cur realm, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	in, out := dca.ExecuteGroup(cross(cur), groupID, expectedAmountIn, amountOutMin, 0)
	group := mustGroup()

	info("ExecuteGroup FOO>BAR:60:0 by keeper")
	detail("input", ufmt.Sprintf("expectedAmountIn %d, amountOutMin %d", expectedAmountIn, amountOutMin))
	detail("round", ufmt.Sprintf("%d, sold %d FOO, orders receive %d BAR, next round at %d", group.Round(), in, out, group.NextExecutionTimestamp()))
	detail("pending", ufmt.Sprintf("execution fee %d BAR", dca.GetPendingExecutionFeeAmount(barPath)))

	return in, out
}

func printExecutionFeeRate() {
	info("SetExecutionFeeRate by admin")
	detail("config", ufmt.Sprintf("executionFeeRate %d bps", dca.GetConfig().ExecutionFeeRate()))
}

func mustOrder(id uint64) *pdca.Order {
	order, err := dca.GetOrder(id)
	if err != nil {
		panic(err.Error())
	}

	return order
}

func mustGroup() *pdca.Group {
	group, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	return group
}

// field extracts a string field from a flat JSON object.
func field(jsonText string, key string) string {
	marker := `"` + key + `":"`

	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}

	start += len(marker)

	return jsonText[start : start+strings.Index(jsonText[start:], `"`)]
}

func parseInt(value string) int64 {
	parsed, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		panic(err.Error())
	}

	return parsed
}

// skipToSlot skips blocks (5s each) until the group's next round is due:
// a new group waits for the first slot of its interval.
func skipToSlot(groupID string) {
	group, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	wait := group.NextExecutionTimestamp() - time.Now().Unix()
	if wait > 0 {
		testing.SkipHeights((wait + 4) / 5)
	}
}

// Assertion helpers panic so a failure aborts the filetest; uassert with a
// bare testing.T only records errors and would let the scenario pass.
func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func ok(cond bool, msg string) {
	if !cond {
		panic("assertion failed: " + msg)
	}
}

func aborts(cur realm, substr string, fn func()) {
	// An empty substring would match any failure, including an unexpected panic.
	if substr == "" {
		panic("aborts needs a non-empty expected error")
	}

	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}

	println("[EXPECT] reverted with \"" + substr + "\"")
}

// info prints an action line, "[INFO] <text>".
func info(text string) {
	println("[INFO] " + text)
}

// detail prints an indented "<key>: <value>" line under an action.
func detail(key string, value string) {
	for len(key) < 8 {
		key += " "
	}

	println("    " + key + ": " + value)
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, pool.GetPoolPath(barPath, fooPath, fee500))
	dca.SetPairPriceLimit(cross(cur), fooPath, barPath, "1")
	dca.SetPairPriceLimit(cross(cur), barPath, fooPath, "1")
	// The loose limit sits far from every pool price: turn the deviation check off.
	dca.SetMaxPoolPriceDeviationRate(cross(cur), 0)
	foo.Transfer(cross(cur), lpAddr, 50_000_000)
	bar.Transfer(cross(cur), lpAddr, 50_000_000)

	testing.SetRealm(lpRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee500,
		-10000,
		10000,
		"10000000",
		"10000000",
		"0",
		"0",
		time.Now().Unix()+3600,
		lpAddr,
		"",
	)
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin
//     mint    : lp adds 10000000 FOO and 10000000 BAR in ticks [-10000, 10000]
//
// [SCENARIO] 1. Only admin or governance sets a valid execution fee rate
// [INFO] Default execution fee rate is 15 bps, at most 1000 bps
// [EXPECT] reverted with "unauthorized"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-018]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-018]"
// [INFO] SetExecutionFeeRate by admin
//     config  : executionFeeRate 1000 bps
// [INFO] SetExecutionFeeRate by admin
//     config  : executionFeeRate 100 bps
//
// [SCENARIO] 2. Alice creates a 3-round order at 100 bps; the quote bounds the fee
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, deposit 30000 FOO, escrow 30000 FOO, execution fee rate 100 bps, quote rate 100 bps
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     round   : sells 10000 FOO, swap out 9991 BAR
//     pool    : gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500
//     fee     : max order rate 100 bps, at most 100 BAR
//     orders  : keep at least 9891 BAR
//
// [SCENARIO] 3. Round 1 charges no fee and credits the whole swap output
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 10000, amountOutMin 9991
//     round   : 1, sold 10000 FOO, orders receive 9991 BAR, next round at 1234567980
//     pending : execution fee 0 BAR
// [INFO] Round 1: swap out 9991 BAR, all credited; protocol_fee received 0 BAR
//     order   : #1 accrued 9990 BAR gross, claimable 9891 BAR net of its 99 BAR fee
//
// [SCENARIO] 4. Alice's claim charges her order's 1% and holds it pending
// [INFO] Claim order #1 by alice
//     paid    : 9891 BAR of 9990 BAR gross, execution fee 99 BAR at 100 bps
//     total   : claimed 9891 BAR, execution fee 99 BAR, pending execution fee 99 BAR
//
// [SCENARIO] 5. Round 2 forwards the pending BAR fee to protocol_fee
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 2, sold 10000 FOO, orders receive 9983 BAR, next round at 1234568040
//     pending : execution fee 0 BAR
// [INFO] Round 2: swap out 9983 BAR, all credited; forwarded the 99 BAR pending fee
//
// [SCENARIO] 6. While collection is halted, round 3 and the collector keep the fee pending
// [INFO] GnoSwap protocol fee halt true by admin
// [INFO] Claim order #1 by alice
//     paid    : 9883 BAR of 9983 BAR gross, execution fee 100 BAR at 100 bps
//     total   : claimed 19774 BAR, execution fee 199 BAR, pending execution fee 100 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 3, sold 10000 FOO, orders receive 9975 BAR, next round at 1234568100
//     pending : execution fee 100 BAR
// [INFO] Round 3: swap out 9975 BAR, all credited; the 100 BAR fee stays pending
// [INFO] CollectPendingExecutionFee BAR by alice
//     fee     : forwarded 0 BAR, pending 100 BAR
//
// [SCENARIO] 7. After the resume anyone forwards the pending fee; the caller earns nothing
// [INFO] GnoSwap protocol fee halt false by admin
// [INFO] CollectPendingExecutionFee BAR by keeper
//     fee     : forwarded 100 BAR, pending 0 BAR
//
// [SCENARIO] 8. Setting the rate to 0 leaves the order at 1%; the last claim completes it
// [INFO] SetExecutionFeeRate by admin
//     config  : executionFeeRate 0 bps
// [INFO] Claim order #1 by alice
//     paid    : 9875 BAR of 9975 BAR gross, execution fee 100 BAR at 100 bps
//     total   : claimed 29649 BAR, execution fee 299 BAR, pending execution fee 100 BAR
// [INFO] CollectPendingExecutionFee BAR by keeper
//     fee     : forwarded 100 BAR, pending 0 BAR
// [INFO] Rounds credited 29949 BAR; alice was paid 29649 BAR, protocol_fee received 299 BAR, 1 BAR dust stays in escrow
//
// [SCENARIO] done
