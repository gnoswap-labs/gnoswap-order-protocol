// PKGPATH: gno.land/r/demo/main

// DCA order - execution fee: like the router's swap fee, it is taken from
// each round's swap output, in the output token, and paid to the round's
// executor; the whole round input is swapped and orders share the remaining
// output pro rata. With a protocol fee too, both fees are computed on the same
// swap output.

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

	executionFeeRate int64 = 30  // 0.3% of the swap output
	protocolFeeRate  int64 = 100 // 1% of the router output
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

	println("[SCENARIO] 1. Admin sets a 0.3% execution fee and no protocol fee")
	testing.SetRealm(adminRealm)
	eq(int64(15), mustConfig(dca.GetConfig()).ExecutionFeeRate()) // the router's default swap fee
	dca.SetExecutionFeeRate(cross(cur), executionFeeRate)
	dca.SetProtocolFeeRate(cross(cur), 0)
	eq(executionFeeRate, mustConfig(dca.GetConfig()).ExecutionFeeRate())

	println("[SCENARIO] 2. Orders are created under the global fees")
	fundAndApprove(cur, aliceRealm, 10_000)
	testing.SetRealm(aliceRealm)
	aliceID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 10_000, 1)

	fundAndApprove(cur, bobRealm, 10_000)
	testing.SetRealm(bobRealm)

	bobID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 1)
	eq(int64(20_000), foo.BalanceOf(dca.Address())) // exactly the order input

	println("[SCENARIO] 3. The quote shows the fee taken from the expected swap output")
	skipToSlot(groupID)

	quote := dca.GetExecutionQuote(groupID)
	swapAmountOut := parseInt(field(quote, "expectedAmountOut"))
	executionFeeAmount := parseInt(field(quote, "expectedExecutionFeeAmount"))
	eq(int64(20_000), parseInt(field(quote, "amountIn")))
	eq(swapAmountOut*executionFeeRate/pdca.BasisPointDenominator, executionFeeAmount)
	eq(swapAmountOut-executionFeeAmount, parseInt(field(quote, "expectedOrderAmountOut")))

	println("[SCENARIO] 4. The whole input is swapped; the executor receives the fee in the output token")
	testing.SetRealm(keeperRealm)
	in, out := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(20_000), in)
	eq(int64(0), foo.BalanceOf(dca.Address()))
	eq(int64(0), foo.BalanceOf(keeperAddr))
	eq(executionFeeAmount, bar.BalanceOf(keeperAddr))
	eq(swapAmountOut-executionFeeAmount, out)

	println("[SCENARIO] 5. Equal orders share the net output equally")
	aliceOut := dca.GetClaimable(aliceID)
	eq(aliceOut, dca.GetClaimable(bobID))
	ok(aliceOut*2 <= out && out-aliceOut*2 <= 2, "orders share the output after the fee")
	println("[INFO] round in:", in, "swap out:", swapAmountOut, "fee:", executionFeeAmount, "out:", out, "per order:", aliceOut)

	println("[SCENARIO] 6. With a protocol fee too, both fees come off the same swap output")
	testing.SetRealm(adminRealm)
	dca.SetProtocolFeeRate(cross(cur), protocolFeeRate)

	fundAndApprove(cur, carolRealm, 10_000)
	testing.SetRealm(carolRealm)
	carolID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 10_000, 1)

	// The idle group runs at once, in the same block as the quote.
	quote = dca.GetExecutionQuote(groupID)
	swapAmountOut = parseInt(field(quote, "expectedAmountOut"))
	executionFeeAmount = parseInt(field(quote, "expectedExecutionFeeAmount"))
	protocolFeeAmount := parseInt(field(quote, "expectedProtocolFeeAmount"))

	eq(swapAmountOut*executionFeeRate/pdca.BasisPointDenominator, executionFeeAmount)
	eq(swapAmountOut*protocolFeeRate/pdca.BasisPointDenominator, protocolFeeAmount)
	eq(swapAmountOut-executionFeeAmount-protocolFeeAmount, parseInt(field(quote, "expectedOrderAmountOut")))

	testing.SetRealm(keeperRealm)

	keeperBarBefore := bar.BalanceOf(keeperAddr)
	in, out = dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(10_000), in)
	eq(swapAmountOut-executionFeeAmount-protocolFeeAmount, out)
	eq(keeperBarBefore+executionFeeAmount, bar.BalanceOf(keeperAddr))
	eq(int64(0), foo.BalanceOf(keeperAddr))
	eq(int64(0), dca.GetPendingProtocolFeeAmount(barPath))

	// Carol's log keeps her rounds and the input she sold in each until her
	// order is claimed; both fees are in DCAGroupExecuted.
	logs, err := dca.GetExecutionLogs(carolID, 10)
	ok(err == nil && len(logs) == 1, "carol's log must exist")
	eq(int64(10_000), logs[0].AmountIn())

	carolOut := dca.GetClaimableAmount(carolID)
	ok(carolOut <= out && out-carolOut <= 1, "carol is paid the output after both fees")
	println("[INFO] round in:", in, "swap out:", swapAmountOut, "execution fee:", executionFeeAmount,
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
}

var t = &testing.T{}

func aborts(cur realm, substr string, fn func()) {
	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}
}

// Output:
// [SCENARIO] 1. Admin sets a 0.3% execution fee and no protocol fee
// [SCENARIO] 2. Orders are created under the global fees
// [SCENARIO] 3. The quote shows the fee taken from the expected swap output
// [SCENARIO] 4. The whole input is swapped; the executor receives the fee in the output token
// [SCENARIO] 5. Equal orders share the net output equally
// [INFO] round in: 20000 swap out: 19945 fee: 59 out: 19886 per order: 9942
// [SCENARIO] 6. With a protocol fee too, both fees come off the same swap output
// [INFO] round in: 10000 swap out: 9961 execution fee: 29 protocol fee: 99 out: 9833
// [SCENARIO] done
