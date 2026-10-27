// PKGPATH: gno.land/r/demo/main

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
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee100     uint32 = 100
	fee500     uint32 = 500
	fee3000    uint32 = 3000
	fee10000   uint32 = 10000
	maxApprove int64  = 9223372036854775806
)

var t = &testing.T{}

var (
	adminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm    = testing.NewUserRealm(adminAddr)
	poolAddr, _   = access.GetAddress(prbac.ROLE_POOL.String())
	routerAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	lpAddr        = testutils.TestAddress("limit-dynamic-lp")
	lpRealm       = testing.NewUserRealm(lpAddr)
	aliceAddr     = testutils.TestAddress("limit-dynamic-alice")
	aliceRealm    = testing.NewUserRealm(aliceAddr)
	keeperAddr    = testutils.TestAddress("limit-dynamic-keeper")
	keeperRealm   = testing.NewUserRealm(keeperAddr)
	devopsAddr    = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	fooPath       = "gno.land/r/onbloc/foo.FOO"
	barPath       = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	// An existing but empty direct pool satisfies order creation. Execution
	// routes are injected later by the keeper, so adding pools never changes
	// the order itself.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), barPath, fooPath, fee10000,
		gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)
	foo.Transfer(cross(cur), aliceAddr, 30_000)
	bar.Transfer(cross(cur), aliceAddr, 30_000)

	testing.SetRealm(aliceRealm)
	bar.Approve(cross(cur), lo.Address(), 20_000)
	aliceBarBeforeOrder := bar.BalanceOf(aliceAddr)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	barEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), barPath, fooPath,
		20_000, 1, 0, time.Now().Unix()+3600,
	)
	eq(uint64(1), orderID)
	eq(aliceBarBeforeOrder-20_000, bar.BalanceOf(aliceAddr))
	eq(barEscrowBefore+20_000, bar.BalanceOf(lo.Address()))
	orderJSON := lo.GetOrderJSON(orderID)
	ok(!strings.Contains(orderJSON, `"poolPath"`), "order JSON must not store a fixed pool")

	shallowPath := setupPool(cur, fee500, "100000")
	deepPath := setupPool(cur, fee3000, "10000000")
	shallowRoutePath := barPath + ":" + fooPath + ":500"
	deepRoutePath := barPath + ":" + fooPath + ":3000"
	emptyRoutePath := barPath + ":" + fooPath + ":10000"
	shallowOutput := dryOutput(barPath, fooPath, 10000, shallowPath)
	deepOutput := dryOutput(barPath, fooPath, 10000, deepPath)
	ok(deepOutput > shallowOutput, "deep fee-3000 pool must quote more than shallow fee-500")
	deepQuote := lo.GetExecutionQuote(orderID, 10000, deepRoutePath)
	eq(deepPath, field(deepQuote, "poolPath"))
	eq(deepOutput, parseInt(field(deepQuote, "routerNetOutput")))
	eq(true, boolField(deepQuote, "executable"))

	// Invalid caller-supplied routes never mutate the order, escrow, or token
	// balances. The multi-hop and split forms reference existing pools.
	aliceFooBeforeInvalid := foo.BalanceOf(aliceAddr)
	aliceBarBeforeInvalid := bar.BalanceOf(aliceAddr)
	fooEscrowBeforeInvalid := foo.BalanceOf(lo.Address())
	barEscrowBeforeInvalid := bar.BalanceOf(lo.Address())
	devopsFooBeforeInvalid := foo.BalanceOf(devopsAddr)
	keeperFooBeforeInvalid := foo.BalanceOf(keeperAddr)
	orderBeforeInvalid := lo.GetOrderJSON(orderID)
	testing.SetRealm(keeperRealm)
	invalidRoutes := []string{
		"",
		"not-a-route",
		fooPath + ":" + barPath + ":500",
		barPath + ":" + fooPath + ":250",
		barPath + ":" + fooPath + ":500*POOL*" +
			fooPath + ":" + barPath + ":500*POOL*" +
			barPath + ":" + fooPath + ":500",
		barPath + ":" + fooPath + ":500," + barPath + ":" + fooPath + ":3000",
	}
	for _, invalidRoutePath := range invalidRoutes {
		assertRouteFailureNoEffects(
			cur, orderID, invalidRoutePath, "[GNOSWAP-ORDER-LIMIT-028]",
			orderBeforeInvalid, aliceFooBeforeInvalid, aliceBarBeforeInvalid,
			fooEscrowBeforeInvalid, barEscrowBeforeInvalid,
			devopsFooBeforeInvalid, keeperFooBeforeInvalid,
		)
	}

	// The supplied empty pool is a valid direct route but cannot fill. Even
	// though fee-500 and fee-3000 pools are executable, execution must not fall
	// back to either one.
	emptyQuote := lo.GetExecutionQuote(orderID, 10000, emptyRoutePath)
	eq(false, boolField(emptyQuote, "executable"))
	ok(strings.Contains(field(emptyQuote, "error"), "[GNOSWAP-ORDER-LIMIT-024]"),
		"the supplied empty pool must remain unexecutable")
	assertRouteFailureNoEffects(
		cur, orderID, emptyRoutePath, "[GNOSWAP-ORDER-LIMIT-024]",
		orderBeforeInvalid, aliceFooBeforeInvalid, aliceBarBeforeInvalid,
		fooEscrowBeforeInvalid, barEscrowBeforeInvalid,
		devopsFooBeforeInvalid, keeperFooBeforeInvalid,
	)

	// Select the shallow pool explicitly even though the deep pool quotes more.
	quote1 := lo.GetExecutionQuote(orderID, 10000, shallowRoutePath)
	eq(shallowPath, field(quote1, "poolPath"))
	quote1Output := parseInt(field(quote1, "routerNetOutput"))
	eq(shallowOutput, quote1Output)
	ok(quote1Output < deepOutput, "quote must use the supplied lower-output pool")
	eq("10000", field(quote1, "amountIn"))
	eq(true, boolField(quote1, "executable"))

	aliceBarBeforeFill1 := bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill1 := foo.BalanceOf(aliceAddr)
	devopsFooBefore := foo.BalanceOf(devopsAddr)
	keeperFooBefore := foo.BalanceOf(keeperAddr)
	actualInput1, routerOutput1 := lo.ExecuteOrder(cross(cur), orderID, 10000, shallowRoutePath)
	eq(int64(10000), actualInput1)
	eq(quote1Output, routerOutput1)
	fee1 := feeFor(routerOutput1, 50)
	eq(aliceBarBeforeFill1, bar.BalanceOf(aliceAddr))
	eq(aliceFooBeforeFill1+routerOutput1-fee1, foo.BalanceOf(aliceAddr))
	eq(devopsFooBefore+fee1, foo.BalanceOf(devopsAddr))
	eq(keeperFooBefore, foo.BalanceOf(keeperAddr))
	eq(barEscrowBefore+10000, bar.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq("ACTIVE", field(lo.GetOrderJSON(orderID), "status"))

	// A new pool appears after the first partial fill. The next keeper call
	// selects it explicitly, proving route choice is per execution.
	newBestPath := setupPool(cur, fee100, "10000000")
	newBestRoutePath := barPath + ":" + fooPath + ":100"
	newBestOutput := dryOutput(barPath, fooPath, 10000, newBestPath)
	deepOutput = dryOutput(barPath, fooPath, 10000, deepPath)
	shallowOutput = dryOutput(barPath, fooPath, 10000, shallowPath)
	quote2 := lo.GetExecutionQuote(orderID, 0, newBestRoutePath)
	eq(newBestPath, field(quote2, "poolPath"))
	quote2Output := parseInt(field(quote2, "routerNetOutput"))
	eq(newBestOutput, quote2Output)
	ok(quote2Output > deepOutput && quote2Output > shallowOutput,
		"new fee-100 pool must quote more than the previously available pools")
	eq("10000", field(quote2, "amountIn"))
	eq(true, boolField(quote2, "executable"))

	aliceBarBeforeFill2 := bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill2 := foo.BalanceOf(aliceAddr)
	actualInput2, routerOutput2 := lo.ExecuteOrder(cross(cur), orderID, 10000, newBestRoutePath)
	eq(int64(10000), actualInput2)
	eq(quote2Output, routerOutput2)
	totalOutput := routerOutput1 + routerOutput2
	totalFee := feeFor(totalOutput, 50)
	fee2 := totalFee - fee1
	eq(aliceBarBeforeFill2, bar.BalanceOf(aliceAddr))
	eq(aliceFooBeforeFill2+routerOutput2-fee2, foo.BalanceOf(aliceAddr))
	eq(devopsFooBefore+totalFee, foo.BalanceOf(devopsAddr))
	eq(keeperFooBefore, foo.BalanceOf(keeperAddr))
	eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	orderJSON = lo.GetOrderJSON(orderID)
	eq("EXECUTED", field(orderJSON, "status"))
	eq("20000", field(orderJSON, "filledInput"))
	eq(intToString(totalOutput), field(orderJSON, "grossOutput"))
	eq(intToString(totalFee), field(orderJSON, "executionFee"))
	eq(intToString(totalOutput-totalFee), field(orderJSON, "userOutput"))
	ok(!strings.Contains(orderJSON, `"poolPath"`), "order JSON must not store a fixed pool")

	// Reverse the earlier bar->foo order with foo->bar. The injected path is
	// directional, while the quote reports the canonical bar:foo pool path.
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	aliceFooBeforeReverseOrder := foo.BalanceOf(aliceAddr)
	reverseID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 1, 0, time.Now().Unix()+3600,
	)
	eq(aliceFooBeforeReverseOrder-1000, foo.BalanceOf(aliceAddr))
	reverseRoutePath := fooPath + ":" + barPath + ":100"
	ok(reverseRoutePath != newBestPath, "reverse route must not use the canonical sorted pool path")
	reverseQuote := lo.GetExecutionQuote(reverseID, 0, reverseRoutePath)
	eq(newBestPath, field(reverseQuote, "poolPath"))
	reverseOutput := parseInt(field(reverseQuote, "routerNetOutput"))
	eq(dryOutput(fooPath, barPath, 1000, newBestPath), reverseOutput)
	eq(true, boolField(reverseQuote, "executable"))
	aliceFooBeforeReverseFill := foo.BalanceOf(aliceAddr)
	aliceBarBeforeReverseFill := bar.BalanceOf(aliceAddr)
	devopsBarBeforeReverse := bar.BalanceOf(devopsAddr)
	keeperBarBeforeReverse := bar.BalanceOf(keeperAddr)
	testing.SetRealm(keeperRealm)
	reverseInput, reverseActualOutput := lo.ExecuteOrder(cross(cur), reverseID, 1000, reverseRoutePath)
	eq(int64(1000), reverseInput)
	eq(reverseOutput, reverseActualOutput)
	reverseFee := feeFor(reverseActualOutput, 50)
	eq(aliceFooBeforeReverseFill, foo.BalanceOf(aliceAddr))
	eq(aliceBarBeforeReverseFill+reverseActualOutput-reverseFee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBeforeReverse+reverseFee, bar.BalanceOf(devopsAddr))
	eq(keeperBarBeforeReverse, bar.BalanceOf(keeperAddr))
	eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
}

func assertRouteFailureNoEffects(
	cur realm,
	orderID uint64,
	routePath string,
	errorCode string,
	orderJSON string,
	aliceFooBalance int64,
	aliceBarBalance int64,
	fooEscrowBalance int64,
	barEscrowBalance int64,
	devopsFooBalance int64,
	keeperFooBalance int64,
) {
	quote := lo.GetExecutionQuote(orderID, 10000, routePath)
	eq(false, boolField(quote, "executable"))
	ok(strings.Contains(field(quote, "error"), errorCode), "route quote must report "+errorCode)
	if !uassert.AbortsContains(t, cur, errorCode, func() {
		lo.ExecuteOrder(cross(cur), orderID, 10000, routePath)
	}) {
		panic("expected abort " + errorCode)
	}
	eq(orderJSON, lo.GetOrderJSON(orderID))
	eq(aliceFooBalance, foo.BalanceOf(aliceAddr))
	eq(aliceBarBalance, bar.BalanceOf(aliceAddr))
	eq(fooEscrowBalance, foo.BalanceOf(lo.Address()))
	eq(barEscrowBalance, bar.BalanceOf(lo.Address()))
	eq(devopsFooBalance, foo.BalanceOf(devopsAddr))
	eq(keeperFooBalance, foo.BalanceOf(keeperAddr))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
}

// setupPool creates a direct pool at tick 0 and adds liquidity from the LP realm.
func setupPool(cur realm, fee uint32, amount string) string {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), barPath, fooPath, fee,
		gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)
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
		amount,
		amount,
		"0",
		"0",
		time.Now().Unix()+3600,
		lpAddr,
		"",
	)
	return pool.GetPoolPath(barPath, fooPath, fee)
}

func dryOutput(input, output string, amount int64, route string) int64 {
	route = input + ":" + output + route[strings.LastIndex(route, ":"):]
	amountIn, amountOut, err := router.DrySwapRoute(
		input, output, intToString(amount), "EXACT_IN", route, "100", "1",
	)
	if err != nil {
		panic(err.Error())
	}
	eq(intToString(amount), amountIn)
	return parseInt(amountOut)
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}

func field(jsonText string, key string) string {
	marker := `"` + key + `":"`
	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}
	start += len(marker)
	end := strings.Index(jsonText[start:], `"`)
	if end < 0 {
		panic("unterminated field " + key + " in " + jsonText)
	}
	return jsonText[start : start+end]
}

func boolField(jsonText string, key string) bool {
	marker := `"` + key + `":`
	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}
	start += len(marker)
	if strings.HasPrefix(jsonText[start:], "true") {
		return true
	}
	if strings.HasPrefix(jsonText[start:], "false") {
		return false
	}
	panic("invalid boolean field " + key + " in " + jsonText)
}

func parseInt(value string) int64 {
	parsed, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		panic(err.Error())
	}
	return parsed
}

func intToString(value int64) string {
	return ufmt.Sprintf("%d", value)
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func ok(condition bool, message string) {
	if !condition {
		panic("assertion failed: " + message)
	}
}
