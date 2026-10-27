// PKGPATH: gno.land/r/demo/main

// DCA order - execution fee: the executor of each round receives
// executionFeeRate of the round input, a global admin-set fee,
// and orders share the remaining output pro rata. With a protocol fee too,
// the execution fee comes off the input before the swap and the protocol fee
// off the swap output, and the round's execution log records both.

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
	dca "gno.land/r/gnoswap/order/dca"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
	minute     int64  = 60

	executionFeeRate int64 = 30  // 0.3% of the round input
	protocolFeeRate  int64 = 100 // 1% of the router output

	// Blocks advance 5 seconds; 61 blocks cover the default 300s TWAP window.
	twapWarmupHeights int64 = 61
)

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	poolAddr, _  = access.GetAddress(prbac.ROLE_POOL.String())
	lpAddr       = testutils.TestAddress("lp")
	lpRealm      = testing.NewUserRealm(lpAddr)
	aliceAddr    = testutils.TestAddress("alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	carolAddr    = testutils.TestAddress("carol")
	carolRealm   = testing.NewUserRealm(carolAddr)
	daveAddr     = testutils.TestAddress("dave")
	daveRealm    = testing.NewUserRealm(daveAddr)
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
	groupID      = fooPath + ":" + barPath + ":60"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)

	println("[SCENARIO] 1. Admin sets a 0.3% execution fee")
	testing.SetRealm(adminRealm)
	dca.SetExecutionFeeRate(cross(cur), executionFeeRate)
	eq(executionFeeRate, mustConfig(dca.GetConfig()).ExecutionFeeRate())

	println("[SCENARIO] 2. Orders are created under the global fees")
	fundAndApprove(cur, aliceRealm, 10_000)
	testing.SetRealm(aliceRealm)
	aliceID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 10_000, 1)

	fundAndApprove(cur, bobRealm, 10_000)
	testing.SetRealm(bobRealm)
	bobID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 10_000, 1)

	println("[SCENARIO] 3. The quote shows the fee and the output of the remaining input")
	quote := dca.GetExecutionQuote(groupID)
	ok(strings.Contains(quote, `"amountIn":"20000","executionFeeAmount":"60"`), quote)

	println("[SCENARIO] 4. The executor receives the fee; the rest is swapped")
	testing.SetRealm(keeperRealm)
	in, out := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(20_000), in)
	eq(int64(60), foo.BalanceOf(keeperAddr))
	eq(int64(0), foo.BalanceOf(dca.Address()))
	ok(strings.Contains(quote, ufmt.Sprintf(`"expectedAmountOut":"%d"`, out)), quote)

	println("[SCENARIO] 5. Equal orders share the net output equally")
	aliceOut := dca.GetClaimableAmount(aliceID)
	eq(aliceOut, dca.GetClaimableAmount(bobID))
	ok(aliceOut*2 <= out && out-aliceOut*2 <= 2, "orders share the output after the fee")
	println("[INFO] round in:", in, "fee:", 60, "out:", out, "per order:", aliceOut)

	println("[SCENARIO] 6. With a protocol fee too, the execution fee comes off the input and the protocol fee off the output")
	testing.SetRealm(adminRealm)
	dca.SetProtocolFeeRate(cross(cur), protocolFeeRate)

	fundAndApprove(cur, carolRealm, 10_000)
	testing.SetRealm(carolRealm)
	carolID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 10_000, 1)

	// The idle group runs at once, in the same block as the quote.
	quote = dca.GetExecutionQuote(groupID)
	executionFeeAmount := parseInt(field(quote, "executionFeeAmount"))
	swapAmountIn := parseInt(field(quote, "swapAmountIn"))
	swapAmountOut := parseInt(field(quote, "expectedAmountOut"))
	protocolFeeAmount := parseInt(field(quote, "expectedProtocolFeeAmount"))
	eq(int64(10_000*executionFeeRate/pdca.BasisPointDenominator), executionFeeAmount)
	eq(int64(10_000)-executionFeeAmount, swapAmountIn)
	eq(swapAmountOut*protocolFeeRate/pdca.BasisPointDenominator, protocolFeeAmount)

	testing.SetRealm(keeperRealm)
	keeperFooBefore := foo.BalanceOf(keeperAddr)
	in, out = dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(10_000), in)
	eq(swapAmountOut-protocolFeeAmount, out)
	eq(keeperFooBefore+executionFeeAmount, foo.BalanceOf(keeperAddr))
	eq(int64(0), dca.GetPendingProtocolFeeAmount(barPath))

	// The round's log records both fees.
	logs, err := dca.GetExecutionLogs(groupID, 10)
	ok(err == nil && len(logs) > 0, "the round's log must exist")
	executionLog := logs[len(logs)-1]
	eq(int64(10_000), executionLog.ExecutedAmountIn())
	eq(executionFeeAmount, executionLog.ExecutionFeeAmount())
	eq(swapAmountOut, executionLog.SwapAmountOut())
	eq(protocolFeeAmount, executionLog.ProtocolFeeAmount())
	eq(out, executionLog.ExecutedAmountOut())

	carolOut := dca.GetClaimableAmount(carolID)
	ok(carolOut <= out && out-carolOut <= 1, "carol is paid the output after both fees")
	println("[INFO] round in:", in, "execution fee:", executionFeeAmount, "swap out:", swapAmountOut,
		"protocol fee:", protocolFeeAmount, "out:", out)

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

func mustConfig(config *pdca.Config, err error) *pdca.Config {
	if err != nil {
		panic(err.Error())
	}

	return config
}

func fundAndApprove(cur realm, user runtime.Realm, amount int64) {
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), user.Address(), amount)
	testing.SetRealm(user)
	foo.Approve(cross(cur), dca.Address(), amount)
}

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

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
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

	// Grow the oracle buffer and let a full TWAP window pass,
	// so the default price guard can evaluate rounds.
	pool.IncreaseObservationCardinalityNext(cross(cur), barPath, fooPath, fee500, 32)
	testing.SkipHeights(twapWarmupHeights)
}

var t = &testing.T{}

func aborts(cur realm, substr string, fn func()) {
	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}
}

// Output:
// [SCENARIO] 1. Admin sets a 0.3% execution fee
// [SCENARIO] 2. Orders are created under the global fees
// [SCENARIO] 3. The quote shows the fee and the output of the remaining input
// [SCENARIO] 4. The executor receives the fee; the rest is swapped
// [SCENARIO] 5. Equal orders share the net output equally
// [INFO] round in: 20000 fee: 60 out: 19885 per order: 9942
// [SCENARIO] 6. With a protocol fee too, the execution fee comes off the input and the protocol fee off the output
// [INFO] round in: 10000 execution fee: 30 swap out: 9931 protocol fee: 99 out: 9832
// [SCENARIO] done
