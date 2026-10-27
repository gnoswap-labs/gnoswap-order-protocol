// PKGPATH: gno.land/r/demo/main

// DCA order - pool selection at execution time: the pair has a shallow
// 0.05% pool and a deep 0.3% pool. Rounds use the eligible pool with the best
// quote (not the lowest fee), the keeper quote matches the execution exactly,
// a manipulated pool is skipped, and a round with no eligible pool reverts.

package main

import (
	"chain/runtime"
	"strconv"
	"strings"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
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
	dca "gno.land/r/gnoswap/order/dca"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	fee3000    uint32 = 3000
	maxApprove int64  = 9223372036854775806
	minute     int64  = 60

	// Blocks advance 5 seconds; 61 blocks cover the default 300s TWAP window.
	twapWarmupHeights int64 = 61
)

var t = &testing.T{}

var (
	adminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm    = testing.NewUserRealm(adminAddr)
	poolAddr, _   = access.GetAddress(prbac.ROLE_POOL.String())
	routerAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	lpAddr        = testutils.TestAddress("lp")
	lpRealm       = testing.NewUserRealm(lpAddr)
	aliceAddr     = testutils.TestAddress("alice")
	aliceRealm    = testing.NewUserRealm(aliceAddr)
	keeperAddr    = testutils.TestAddress("keeper")
	keeperRealm   = testing.NewUserRealm(keeperAddr)
	attackerAddr  = testutils.TestAddress("attacker")
	attackerRealm = testing.NewUserRealm(attackerAddr)
	fooPath       = "gno.land/r/onbloc/foo.FOO"
	barPath       = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	shallowPool := setupPool(cur, fee500, "100000") // low fee, thin liquidity
	deepPool := setupPool(cur, fee3000, "10000000") // higher fee, deep liquidity
	testing.SkipHeights(twapWarmupHeights)

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 100_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 100_000)
	dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 5)
	groupID := fooPath + ":" + barPath + ":60:0"
	skipToSlot(groupID)

	println("[SCENARIO] 1. The quote ranks pools by output, not by fee tier")

	quote := dca.GetExecutionQuote(groupID)
	eq(deepPool, field(quote, "selectedPool"))
	ok(strings.Contains(quote, `"poolPath":"`+shallowPool+`"`), quote)
	ok(strings.Contains(quote, `"poolPath":"`+deepPool+`"`), quote)
	ok(!strings.Contains(quote, `"eligible":false`), quote)
	println("[INFO] quote:", quote)

	println("[SCENARIO] 2. ExecuteGroup uses the quoted pool and receives the quoted output")
	testing.SetRealm(keeperRealm)

	expected, _ := strconv.ParseInt(field(quote, "expectedAmountOut"), 10, 64)
	expectedOrderOut, _ := strconv.ParseInt(field(quote, "expectedOrderAmountOut"), 10, 64)
	in1, out1 := dca.ExecuteGroup(cross(cur), groupID, 10_000, expected)
	eq(int64(10_000), in1)
	// Only the deep pool quoted this output (the shallow pool quotes less).
	eq(expectedOrderOut, out1) // the router output less the default execution fee

	println("[SCENARIO] 3. A manipulated pool is ineligible; the round falls back to the other pool")
	testing.SkipHeights(minute / 5)
	swap(cur, deepPool, fooPath, barPath, 2_000_000)
	quote = dca.GetExecutionQuote(groupID)
	eq(shallowPool, field(quote, "selectedPool"))
	ok(strings.Contains(quote, "[GNOSWAP-ORDER-DCA-023]"), quote)

	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(shallowPool, field(dca.GetGroupJSON(groupID), "lastPoolPath"))

	println("[SCENARIO] 4. With every pool manipulated, the round reverts with each reason")
	testing.SkipHeights(minute / 5)
	swap(cur, deepPool, fooPath, barPath, 2_000_000)
	swap(cur, shallowPool, fooPath, barPath, 50_000)
	eq("", field(dca.GetExecutionQuote(groupID), "selectedPool"))
	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-026]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	})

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

// swap sells amountIn of inputToken on poolPath as the attacker.
func swap(cur realm, poolPath string, inputToken string, outputToken string, amountIn int64) {
	fund(cur, attackerRealm, inputToken, amountIn)

	testing.SetRealm(attackerRealm)
	router.ExactInSingleSwapRoute(
		cross(cur),
		inputToken,
		outputToken,
		strconv.FormatInt(amountIn, 10),
		inputToken+":"+outputToken+":"+poolPath[strings.LastIndex(poolPath, ":")+1:],
		"0",
		"0",
		time.Now().Unix()+3600,
		"",
	)
}

func fund(cur realm, user runtime.Realm, token string, amount int64) {
	testing.SetRealm(adminRealm)
	if token == fooPath {
		foo.Transfer(cross(cur), user.Address(), amount)
	} else {
		bar.Transfer(cross(cur), user.Address(), amount)
	}

	testing.SetRealm(user)
	if token == fooPath {
		foo.Approve(cross(cur), poolAddr, maxApprove)
		foo.Approve(cross(cur), routerAddr, maxApprove)
	} else {
		bar.Approve(cross(cur), poolAddr, maxApprove)
		bar.Approve(cross(cur), routerAddr, maxApprove)
	}
}

// setupPool creates the BAR/FOO pool of a fee tier at tick 0, adds liquidity,
// and grows its oracle buffer. It returns the pool path.
func setupPool(cur realm, fee uint32, liquidity string) string {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), lpAddr, 50_000_000)
	bar.Transfer(cross(cur), lpAddr, 50_000_000)

	testing.SetRealm(lpRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee,
		-12000,
		12000,
		liquidity,
		liquidity,
		"0",
		"0",
		time.Now().Unix()+3600,
		lpAddr,
		"",
	)

	pool.IncreaseObservationCardinalityNext(cross(cur), barPath, fooPath, fee, 32)

	return pool.GetPoolPath(barPath, fooPath, fee)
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

// Output:
// [SCENARIO] 1. The quote ranks pools by output, not by fee tier
// [INFO] quote: {"groupId":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60","inputToken":"gno.land/r/onbloc/foo.FOO","outputToken":"gno.land/r/onbloc/bar.BAR","amountIn":"10000","executionFeeAmount":"0","swapAmountIn":"10000","executable":true,"selectedPool":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000","expectedAmountOut":"9951","protocolFeeRate":"0","expectedProtocolFeeAmount":"0","expectedOrderAmountOut":"9951","candidates":[{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500","eligible":true,"ineligibleReason":"","amountOut":"9549"},{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000","eligible":true,"ineligibleReason":"","amountOut":"9951"}]}
// [SCENARIO] 2. ExecuteGroup uses the quoted pool and receives the quoted output
// [SCENARIO] 3. A manipulated pool is ineligible; the round falls back to the other pool
// [SCENARIO] 4. With every pool manipulated, the round reverts with each reason
// [SCENARIO] done
