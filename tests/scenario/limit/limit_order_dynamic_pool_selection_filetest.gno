// PKGPATH: gno.land/r/demo/main

package main

import (
	"strconv"
	"strings"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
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
	// An existing but empty pair pool is enough to create an order. The order
	// is created before any candidate has executable liquidity.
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
	foo.Approve(cross(cur), lo.Address(), 20_000)
	aliceFooBeforeOrder := foo.BalanceOf(aliceAddr)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		20_000, 1, 0, time.Now().Unix()+3600,
	)
	eq(uint64(1), orderID)
	eq(aliceFooBeforeOrder-20_000, foo.BalanceOf(aliceAddr))
	eq(fooEscrowBefore+20_000, foo.BalanceOf(lo.Address()))
	orderJSON := lo.GetOrderJSON(orderID)
	ok(!strings.Contains(orderJSON, `"poolPath"`), "order JSON must not store a fixed pool")

	// The order was created against a pair pool with no executable liquidity.
	emptyQuote := lo.GetExecutionQuote(orderID, 0)
	eq(false, boolField(emptyQuote, "executable"))
	eq("", field(emptyQuote, "poolPath"))
	ok(strings.Contains(field(emptyQuote, "error"), "[GNOSWAP-ORDER-LIMIT-024]"),
		"an empty existing pool leaves the order unexecutable until liquidity appears")
	eq("ACTIVE", field(lo.GetOrderJSON(orderID), "status"))
	// Add a shallow fee-500 pool and a deep fee-3000 pool after order creation.
	shallowPath := setupPool(cur, fee500, "100000")
	deepPath := setupPool(cur, fee3000, "10000000")
	_, _, emptyErr := router.DrySwapRoute(
		fooPath, barPath, "10000", "EXACT_IN", fooPath+":"+barPath+":10000", "100", "1",
	)
	ok(emptyErr != nil, "empty candidate pool must fail its dry quote")

	shallowOutput := dryOutput(fooPath, barPath, 10000, shallowPath)
	deepOutput := dryOutput(fooPath, barPath, 10000, deepPath)
	ok(deepOutput > shallowOutput, "deep fee-3000 pool must quote more than shallow fee-500")
	quote1 := lo.GetExecutionQuote(orderID, 10000)
	eq(deepPath, field(quote1, "poolPath"))
	quote1Output := parseInt(field(quote1, "routerNetOutput"))
	eq(deepOutput, quote1Output)
	ok(quote1Output > shallowOutput, "quote must choose the higher-output pool")
	eq("10000", field(quote1, "amountIn"))
	eq(true, boolField(quote1, "executable"))

	aliceFooBeforeFill1 := foo.BalanceOf(aliceAddr)
	aliceBarBeforeFill1 := bar.BalanceOf(aliceAddr)
	devopsBarBefore := bar.BalanceOf(devopsAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	testing.SetRealm(keeperRealm)
	actualInput1, routerOutput1 := lo.ExecuteOrder(cross(cur), orderID, 10000)
	eq(int64(10000), actualInput1)
	eq(quote1Output, routerOutput1)
	fee1 := feeFor(routerOutput1, 50)
	eq(aliceFooBeforeFill1, foo.BalanceOf(aliceAddr))
	eq(aliceBarBeforeFill1+routerOutput1-fee1, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore+fee1, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(fooEscrowBefore+10000, foo.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq("ACTIVE", field(lo.GetOrderJSON(orderID), "status"))

	// A lower-fee, deep pool is created after the partial fill. The existing
	// order re-quotes and switches pools for its later fill.
	newBestPath := setupPool(cur, fee100, "10000000")
	newBestOutput := dryOutput(fooPath, barPath, 10000, newBestPath)
	deepOutput = dryOutput(fooPath, barPath, 10000, deepPath)
	shallowOutput = dryOutput(fooPath, barPath, 10000, shallowPath)
	quote2 := lo.GetExecutionQuote(orderID, 0)
	eq(newBestPath, field(quote2, "poolPath"))
	quote2Output := parseInt(field(quote2, "routerNetOutput"))
	eq(newBestOutput, quote2Output)
	ok(quote2Output > deepOutput && quote2Output > shallowOutput,
		"new fee-100 pool must become the best quote for the remaining fill")
	eq("10000", field(quote2, "amountIn"))
	eq(true, boolField(quote2, "executable"))

	aliceFooBeforeFill2 := foo.BalanceOf(aliceAddr)
	aliceBarBeforeFill2 := bar.BalanceOf(aliceAddr)
	testing.SetRealm(keeperRealm)
	actualInput2, routerOutput2 := lo.ExecuteOrder(cross(cur), orderID, 10000)
	eq(int64(10000), actualInput2)
	eq(quote2Output, routerOutput2)
	totalOutput := routerOutput1 + routerOutput2
	totalFee := feeFor(totalOutput, 50)
	fee2 := totalFee - fee1
	eq(aliceFooBeforeFill2, foo.BalanceOf(aliceAddr))
	eq(aliceBarBeforeFill2+routerOutput2-fee2, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore+totalFee, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	orderJSON = lo.GetOrderJSON(orderID)
	eq("EXECUTED", field(orderJSON, "status"))
	eq("20000", field(orderJSON, "filledInput"))
	eq(intToString(totalOutput), field(orderJSON, "grossOutput"))
	eq(intToString(totalFee), field(orderJSON, "executionFee"))
	eq(intToString(totalOutput-totalFee), field(orderJSON, "userOutput"))
	ok(!strings.Contains(orderJSON, `"poolPath"`), "order JSON must not store a fixed pool")

	// Dynamic selection also applies in reverse token direction.
	testing.SetRealm(aliceRealm)
	bar.Approve(cross(cur), lo.Address(), 1000)
	aliceBarBeforeReverseOrder := bar.BalanceOf(aliceAddr)
	reverseID := lo.CreateOrder(
		cross(cur), barPath, fooPath,
		1000, 1, 0, time.Now().Unix()+3600,
	)
	eq(aliceBarBeforeReverseOrder-1000, bar.BalanceOf(aliceAddr))
	reverseQuote := lo.GetExecutionQuote(reverseID, 0)
	eq(newBestPath, field(reverseQuote, "poolPath"))
	reverseOutput := parseInt(field(reverseQuote, "routerNetOutput"))
	eq(true, boolField(reverseQuote, "executable"))
	aliceFooBeforeReverseFill := foo.BalanceOf(aliceAddr)
	devopsFooBeforeReverse := foo.BalanceOf(devopsAddr)
	keeperFooBeforeReverse := foo.BalanceOf(keeperAddr)
	testing.SetRealm(keeperRealm)
	reverseInput, reverseActualOutput := lo.ExecuteOrder(cross(cur), reverseID, 1000)
	eq(int64(1000), reverseInput)
	eq(reverseOutput, reverseActualOutput)
	reverseFee := feeFor(reverseActualOutput, 50)
	eq(aliceFooBeforeReverseFill+reverseActualOutput-reverseFee, foo.BalanceOf(aliceAddr))
	eq(devopsFooBeforeReverse+reverseFee, foo.BalanceOf(devopsAddr))
	eq(keeperFooBeforeReverse, foo.BalanceOf(keeperAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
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
