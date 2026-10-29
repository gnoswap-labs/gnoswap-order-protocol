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
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/halt/v1"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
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

func main(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)

	setupPoolAndLiquidity(cur)

	println("[SCENARIO] 1. Only admin or governance sets a valid execution fee rate")
	// The fee follows the router's swap fee: 15 bps by default, at most 10%.
	eq(int64(15), dca.GetConfig().ExecutionFeeRate())
	eq(int64(1_000), pdca.MaxExecutionFeeRate)
	testing.SetRealm(keeperRealm)
	aborts(cur, "unauthorized", func() { dca.SetExecutionFeeRate(cross(cur), executionFeeRate) })
	testing.SetRealm(adminRealm)
	eq(int64(15), dca.GetConfig().ExecutionFeeRate()) // the router's default swap fee
	aborts(cur, "[GNOSWAP-ORDER-DCA-027]", func() { dca.SetExecutionFeeRate(cross(cur), 1_001) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-027]", func() { dca.SetExecutionFeeRate(cross(cur), -1) })
	dca.SetExecutionFeeRate(cross(cur), pdca.MaxExecutionFeeRate)
	eq(pdca.MaxExecutionFeeRate, dca.GetConfig().ExecutionFeeRate())
	dca.SetExecutionFeeRate(cross(cur), executionFeeRate)
	eq(executionFeeRate, dca.GetConfig().ExecutionFeeRate())

	println("[SCENARIO] 2. Alice creates a 3-round order; the quote shows the fee")
	foo.Transfer(cross(cur), aliceAddr, 30_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 30_000)
	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 3)

	skipToSlot(groupID)

	quote := dca.GetExecutionQuote(groupID)
	ok(strings.Contains(quote, `"executionFeeRate":"100"`), quote)
	println("[INFO] quote:", quote)

	println("[SCENARIO] 3. Round 1 sends the fee to protocol_fee and credits the rest")
	// The quote and the round run in the same block, so they match exactly.
	swapOut1 := parseInt(field(quote, "expectedAmountOut"))
	fee1 := parseInt(field(quote, "expectedExecutionFeeAmount"))
	eq(swapOut1*executionFeeRate/pdca.BasisPointDenominator, fee1)
	eq(swapOut1-fee1, parseInt(field(quote, "expectedOrderAmountOut")))

	testing.SetRealm(keeperRealm)

	feeBefore := bar.BalanceOf(protocolFeeAddr)
	in1, out1 := dca.ExecuteGroup(cross(cur), groupID, parseInt(field(quote, "amountIn")), swapOut1)
	eq(int64(10_000), in1)
	eq(swapOut1-fee1, out1)
	eq(out1, bar.BalanceOf(dca.Address()))
	// protocol_fee also receives the router fee of the swap.
	ok(bar.BalanceOf(protocolFeeAddr)-feeBefore >= fee1, "protocol_fee must receive the DCA fee")
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))

	println("[INFO] round 1 swap out:", swapOut1, "fee:", fee1, "orders:", out1)

	println("[SCENARIO] 4. The order is paid only the output after the fee")

	claimable1 := dca.GetClaimableAmount(orderID)
	ok(claimable1 <= out1 && out1-claimable1 <= 1, "claimable must be the net output minus dust")

	println("[SCENARIO] 5. While collection is halted the fee stays pending")
	testing.SetRealm(adminRealm)
	halt.SetOperationStatus(cross(cur), halt.OpTypeProtocolFee, true)
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)

	feeBefore = bar.BalanceOf(protocolFeeAddr)
	_, out2 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	pending := dca.GetPendingExecutionFeeAmount(barPath)
	ok(pending > 0, "the halted fee must stay pending")
	eq(feeBefore, bar.BalanceOf(protocolFeeAddr))
	eq(out1+out2+pending, bar.BalanceOf(dca.Address()))

	println("[SCENARIO] 6. The next round forwards the pending fee with its own")
	testing.SetRealm(adminRealm)
	halt.SetOperationStatus(cross(cur), halt.OpTypeProtocolFee, false)
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)

	_, out3 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	ok(bar.BalanceOf(protocolFeeAddr)-feeBefore > pending, "round 3 must forward the pending fee and its own")
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	eq(out1+out2+out3, bar.BalanceOf(dca.Address()))

	println("[SCENARIO] 7. Resetting the rate keeps earlier rounds net of their fee")
	testing.SetRealm(adminRealm)
	dca.SetExecutionFeeRate(cross(cur), 0)
	testing.SetRealm(aliceRealm)

	claimed := dca.Claim(cross(cur), orderID)
	ok(claimed <= out1+out2+out3 && out1+out2+out3-claimed <= 3, "claim pays the net output of all rounds")
	ok(!orderExists(orderID), "completed order is deleted")

	println("[SCENARIO] done")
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
	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	dca.AddWhitelistedPool(cross(cur), pool.GetPoolPath(barPath, fooPath, fee500))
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
// [SCENARIO] 1. Only admin or governance sets a valid execution fee rate
// [SCENARIO] 2. Alice creates a 3-round order; the quote shows the fee
// [INFO] quote: {"groupId":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0","inputToken":"gno.land/r/onbloc/foo.FOO","outputToken":"gno.land/r/onbloc/bar.BAR","amountIn":"10000","executable":true,"selectedPool":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500","expectedAmountOut":"9977","executionFeeRate":"100","expectedExecutionFeeAmount":"99","expectedOrderAmountOut":"9878","candidates":[{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500","eligible":true,"ineligibleReason":"","amountOut":"9977"}]}
// [SCENARIO] 3. Round 1 sends the fee to protocol_fee and credits the rest
// [INFO] round 1 swap out: 9977 fee: 99 orders: 9878
// [SCENARIO] 4. The order is paid only the output after the fee
// [SCENARIO] 5. While collection is halted the fee stays pending
// [SCENARIO] 6. The next round forwards the pending fee with its own
// [SCENARIO] 7. Resetting the rate keeps earlier rounds net of their fee
// [SCENARIO] done
