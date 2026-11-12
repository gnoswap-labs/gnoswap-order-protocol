// PKGPATH: gno.land/r/demo/main

// DCA order - execution fee: ExecuteGroup deducts the configured execution fee
// from each round's output once, forwards it to the protocol fee realm, and
// credits only the rest to the orders. While collection is halted the fee is
// held as pending and forwarded by the next round of the same token.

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
)

var (
	orderID          uint64
	quote            string
	out1, out2, out3 int64
	feeBefore        int64
	pending          int64
)

func main(cur realm) {
	setup(cur)
	setExecutionFeeRate(cur)
	createOrderAndQuote(cur)
	sendFeeToProtocolFee(cur)
	payOutputAfterFee()
	keepFeePendingWhileHalted(cur)
	forwardPendingFee(cur)
	resetRate(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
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
	eq(int64(15), dca.GetConfig().ExecutionFeeRate()) // the router's default swap fee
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
	println("[SCENARIO] 2. Alice creates a 3-round order; the quote shows the fee")
	foo.Transfer(cross(cur), aliceAddr, 30_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 30_000)
	orderID = dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 3)

	info("CreateOrder by alice")
	detail("input", "FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 3 rounds")
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, deposit 30000 FOO, escrow %d FOO", orderID, foo.BalanceOf(dca.Address())))

	skipToSlot(groupID)

	quote = dca.GetExecutionQuote(groupID)
	ok(strings.Contains(quote, `"executionFeeRate":"100"`), quote)
	info("GetExecutionQuote FOO>BAR:60:0")
	detail("round", "sells "+field(quote, "amountIn")+" FOO, swap out "+field(quote, "expectedAmountOut")+" BAR")
	detail("pool", field(quote, "selectedPool"))
	detail("fee", "rate "+field(quote, "executionFeeRate")+" bps, "+field(quote, "expectedExecutionFeeAmount")+" BAR")
	detail("orders", "receive "+field(quote, "expectedOrderAmountOut")+" BAR")
	println()
}

func sendFeeToProtocolFee(cur realm) {
	println("[SCENARIO] 3. Round 1 sends the fee to protocol_fee and credits the rest")
	// The quote and the round run in the same block, so they match exactly.
	swapOut1 := parseInt(field(quote, "expectedAmountOut"))
	fee1 := parseInt(field(quote, "expectedExecutionFeeAmount"))
	eq(swapOut1*executionFeeRate/pdca.BasisPointDenominator, fee1)
	eq(swapOut1-fee1, parseInt(field(quote, "expectedOrderAmountOut")))

	testing.SetRealm(keeperRealm)

	feeBefore = bar.BalanceOf(protocolFeeAddr)

	var in1 int64

	in1, out1 = executeGroup(cur, parseInt(field(quote, "amountIn")), swapOut1)
	eq(int64(10_000), in1)
	eq(swapOut1-fee1, out1)
	eq(out1, bar.BalanceOf(dca.Address()))
	// The pool swap charges no router fee: protocol_fee receives the DCA fee only.
	eq(fee1, bar.BalanceOf(protocolFeeAddr)-feeBefore)
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))

	info(ufmt.Sprintf("Round 1: swap out %d BAR, execution fee %d BAR, orders receive %d BAR", swapOut1, fee1, out1))
	detail("fees", ufmt.Sprintf("protocol_fee received %d BAR (execution fee only)", bar.BalanceOf(protocolFeeAddr)-feeBefore))
	println()
}

func payOutputAfterFee() {
	println("[SCENARIO] 4. The order is paid only the output after the fee")

	claimable1 := dca.GetClaimableAmount(orderID)
	ok(claimable1 <= out1 && out1-claimable1 <= 1, "claimable must be the net output minus dust")
	info(ufmt.Sprintf("Order #%d can claim %d BAR of the %d BAR credited to orders", orderID, claimable1, out1))
	println()
}

func keepFeePendingWhileHalted(cur realm) {
	println("[SCENARIO] 5. While collection is halted the fee stays pending")
	testing.SetRealm(adminRealm)
	halt.SetOperationStatus(cross(cur), halt.OpTypeProtocolFee, true)
	info("GnoSwap protocol fee halt true by admin")
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)

	feeBefore = bar.BalanceOf(protocolFeeAddr)
	_, out2 = executeGroup(cur, 0, 0)
	pending = dca.GetPendingExecutionFeeAmount(barPath)
	ok(pending > 0, "the halted fee must stay pending")
	eq(feeBefore, bar.BalanceOf(protocolFeeAddr))
	eq(out1+out2+pending, bar.BalanceOf(dca.Address()))
	info(ufmt.Sprintf("The round's %d BAR execution fee stays pending in escrow (%d BAR)", pending, bar.BalanceOf(dca.Address())))
	println()
}

func forwardPendingFee(cur realm) {
	println("[SCENARIO] 6. The next round forwards the pending fee with its own")
	testing.SetRealm(adminRealm)
	halt.SetOperationStatus(cross(cur), halt.OpTypeProtocolFee, false)
	info("GnoSwap protocol fee halt false by admin")
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)

	_, out3 = executeGroup(cur, 0, 0)

	ok(bar.BalanceOf(protocolFeeAddr)-feeBefore > pending, "round 3 must forward the pending fee and its own")
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	eq(out1+out2+out3, bar.BalanceOf(dca.Address()))
	info(ufmt.Sprintf("protocol_fee received %d BAR since the halt; nothing is pending", bar.BalanceOf(protocolFeeAddr)-feeBefore))
	println()
}

func resetRate(cur realm) {
	println("[SCENARIO] 7. Resetting the rate keeps earlier rounds net of their fee")
	testing.SetRealm(adminRealm)
	dca.SetExecutionFeeRate(cross(cur), 0)
	printExecutionFeeRate()
	testing.SetRealm(aliceRealm)

	claimed := dca.Claim(cross(cur), orderID)
	ok(claimed <= out1+out2+out3 && out1+out2+out3-claimed <= 3, "claim pays the net output of all rounds")
	ok(!orderExists(orderID), "completed order is deleted")
	info(ufmt.Sprintf("Claim order #%d by alice", orderID))
	detail("paid", ufmt.Sprintf("%d BAR to alice of the %d BAR credited, order completed and deleted", claimed, out1+out2+out3))
	println()
}

// executeGroup runs the group's next round as the keeper and prints it.
func executeGroup(cur realm, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	in, out := dca.ExecuteGroup(cross(cur), groupID, expectedAmountIn, amountOutMin, 0)
	group, _ := dca.GetGroup(groupID)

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

// orderExists reports whether an order is still stored.
func orderExists(orderID uint64) bool {
	_, err := dca.GetOrder(orderID)
	return err == nil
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
// [SCENARIO] 2. Alice creates a 3-round order; the quote shows the fee
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, deposit 30000 FOO, escrow 30000 FOO
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     round   : sells 10000 FOO, swap out 9991 BAR
//     pool    : gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500
//     fee     : rate 100 bps, 99 BAR
//     orders  : receive 9892 BAR
//
// [SCENARIO] 3. Round 1 sends the fee to protocol_fee and credits the rest
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 10000, amountOutMin 9991
//     round   : 1, sold 10000 FOO, orders receive 9892 BAR, next round at 1234567980
//     pending : execution fee 0 BAR
// [INFO] Round 1: swap out 9991 BAR, execution fee 99 BAR, orders receive 9892 BAR
//     fees    : protocol_fee received 99 BAR (execution fee only)
//
// [SCENARIO] 4. The order is paid only the output after the fee
// [INFO] Order #1 can claim 9891 BAR of the 9892 BAR credited to orders
//
// [SCENARIO] 5. While collection is halted the fee stays pending
// [INFO] GnoSwap protocol fee halt true by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 2, sold 10000 FOO, orders receive 9884 BAR, next round at 1234568040
//     pending : execution fee 99 BAR
// [INFO] The round's 99 BAR execution fee stays pending in escrow (19875 BAR)
//
// [SCENARIO] 6. The next round forwards the pending fee with its own
// [INFO] GnoSwap protocol fee halt false by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 3, sold 10000 FOO, orders receive 9876 BAR, next round at 1234568100
//     pending : execution fee 0 BAR
// [INFO] protocol_fee received 198 BAR since the halt; nothing is pending
//
// [SCENARIO] 7. Resetting the rate keeps earlier rounds net of their fee
// [INFO] SetExecutionFeeRate by admin
//     config  : executionFeeRate 0 bps
// [INFO] Claim order #1 by alice
//     paid    : 29651 BAR to alice of the 29652 BAR credited, order completed and deleted
//
// [SCENARIO] done
