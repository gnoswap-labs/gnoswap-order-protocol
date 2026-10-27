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

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var t = &testing.T{}

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	poolAddr, _  = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr    = testutils.TestAddress("execution-alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("execution-bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	keeperAddr   = testutils.TestAddress("execution-keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	devopsAddr   = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	expectedQuotePoolPath := pool.GetPoolPath(barPath, fooPath, fee500)
	routePath := fooPath + ":" + barPath + ":500"

	// Admin policy changes affect new orders; each order retains its own fee.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeBps(cross(cur), 30)
	lo.SetOrderDeadlines(cross(cur), 600, 86400)
	lo.SetMaxCleanupBatch(cross(cur), 7)
	assertConfig("30", "600", "86400", "7")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	devopsBarBefore := bar.BalanceOf(devopsAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	oldOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)
	eq(uint64(1), oldOrderID)
	eq("30", field(lo.GetOrderJSON(oldOrderID), "feeBps"))
	ok(!strings.Contains(lo.GetOrderJSON(oldOrderID), `"poolPath"`), "order JSON must not store a fixed pool")

	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeBps(cross(cur), 10)
	assertConfig("10", "600", "86400", "7")
	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore := foo.BalanceOf(bobAddr)
	bobBarBefore := bar.BalanceOf(bobAddr)
	newOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)
	eq(uint64(2), newOrderID)
	eq("10", field(lo.GetOrderJSON(newOrderID), "feeBps"))
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))

	// Invalid fills leave escrow and both orders unchanged.
	testing.SetRealm(keeperRealm)
	escrowBeforeInvalid := foo.BalanceOf(lo.Address())
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 0, routePath)
	})
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 1001, routePath)
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	eq(aliceBarBefore, bar.BalanceOf(aliceAddr))
	eq(bobBarBefore, bar.BalanceOf(bobAddr))
	eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(escrowBeforeInvalid, foo.BalanceOf(lo.Address()))
	eq("0", field(lo.GetOrderJSON(oldOrderID), "filledInput"))
	eq("0", field(lo.GetOrderJSON(newOrderID), "filledInput"))

	// The quote describes the remaining order without executing or changing it.
	testing.SetRealm(aliceRealm)
	quote := lo.GetExecutionQuote(oldOrderID, 0, routePath)
	quoteOutput := parseInt(field(quote, "routerNetOutput"))
	quoteFee := feeFor(quoteOutput, 30)
	eq("1", field(quote, "orderId"))
	eq(expectedQuotePoolPath, field(quote, "poolPath"))
	eq("1000", field(quote, "amountIn"))
	eq(intToString(quoteFee), field(quote, "executionFee"))
	eq(intToString(quoteOutput-quoteFee), field(quote, "userOutput"))
	eq("900", field(quote, "minimumUserOutput"))
	eq(true, boolField(quote, "executable"))
	eq("", field(quote, "error"))
	eq("0", field(lo.GetOrderJSON(oldOrderID), "filledInput"))

	// Dependency-owned admin errors have no numeric code; verify denial and
	// unchanged policy/state rather than pinning their wording.
	aborts(cur, "", func() {
		lo.SetExecutionFeeBps(cross(cur), 20)
	})
	aborts(cur, "", func() {
		lo.SetOrderDeadlines(cross(cur), 600, 7200)
	})
	aborts(cur, "", func() {
		lo.SetMaxCleanupBatch(cross(cur), 8)
	})
	aborts(cur, "", func() {
		lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	})
	assertConfig("10", "600", "86400", "7")
	eq("30", field(lo.GetOrderJSON(oldOrderID), "feeBps"))
	eq("10", field(lo.GetOrderJSON(newOrderID), "feeBps"))
	testing.SetRealm(keeperRealm)

	// A partial execution establishes live state before a same-version upgrade.
	oldInput1, oldOutput1 := lo.ExecuteOrder(cross(cur), oldOrderID, 400, routePath)
	eq(int64(400), oldInput1)
	oldFee1 := feeFor(oldOutput1, 30)
	eq(aliceBarBefore+oldOutput1-oldFee1, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore+oldFee1, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	oldPartialJSON := lo.GetOrderJSON(oldOrderID)
	eq("ACTIVE", field(oldPartialJSON, "status"))
	eq("400", field(oldPartialJSON, "filledInput"))
	eq("600", field(oldPartialJSON, "remainingInput"))
	eq(intToString(oldOutput1), field(oldPartialJSON, "grossOutput"))
	eq(intToString(oldFee1), field(oldPartialJSON, "executionFee"))
	eq(intToString(oldOutput1-oldFee1), field(oldPartialJSON, "userOutput"))

	testing.SetRealm(adminRealm)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	assertConfig("10", "600", "86400", "7")
	oldAfterUpgrade := lo.GetOrderJSON(oldOrderID)
	eq("ACTIVE", field(oldAfterUpgrade, "status"))
	eq("400", field(oldAfterUpgrade, "filledInput"))
	eq("600", field(oldAfterUpgrade, "remainingInput"))
	eq("30", field(oldAfterUpgrade, "feeBps"))
	eq(intToString(oldOutput1), field(oldAfterUpgrade, "grossOutput"))
	eq(intToString(oldFee1), field(oldAfterUpgrade, "executionFee"))
	eq("1,2", lo.GetOrderIDs(0, 10))

	// Finish the old order at its snapshotted fee, then execute the new-fee order.
	testing.SetRealm(keeperRealm)
	oldInput2, oldOutput2 := lo.ExecuteOrder(cross(cur), oldOrderID, 600, routePath)
	eq(int64(600), oldInput2)
	oldGross := oldOutput1 + oldOutput2
	oldTotalFee := feeFor(oldGross, 30)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+oldGross-oldTotalFee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore+oldTotalFee, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq("EXECUTED", field(lo.GetOrderJSON(oldOrderID), "status"))
	eq("30", field(lo.GetOrderJSON(oldOrderID), "feeBps"))
	eq(intToString(oldGross), field(lo.GetOrderJSON(oldOrderID), "grossOutput"))
	eq(intToString(oldTotalFee), field(lo.GetOrderJSON(oldOrderID), "executionFee"))
	eq(intToString(oldGross-oldTotalFee), field(lo.GetOrderJSON(oldOrderID), "userOutput"))

	newInput, newOutput := lo.ExecuteOrder(cross(cur), newOrderID, 1000, routePath)
	eq(int64(1000), newInput)
	newFee := feeFor(newOutput, 10)
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))
	eq(devopsBarBefore+oldTotalFee+newFee, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq("EXECUTED", field(lo.GetOrderJSON(newOrderID), "status"))
	eq("10", field(lo.GetOrderJSON(newOrderID), "feeBps"))
	eq(intToString(newOutput), field(lo.GetOrderJSON(newOrderID), "grossOutput"))
	eq(intToString(newFee), field(lo.GetOrderJSON(newOrderID), "executionFee"))
	eq("1", lo.GetOrderIDsByOwner(aliceAddr, 0, 10))
	eq("2", lo.GetOrderIDsByOwner(bobAddr, 0, 10))

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-011]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 1, routePath)
	})
	eq(aliceBarBefore+oldGross-oldTotalFee, bar.BalanceOf(aliceAddr))
	eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))
	eq(devopsBarBefore+oldTotalFee+newFee, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	// A completed order remains queryable, but its quote is no longer executable.
	completedQuote := lo.GetExecutionQuote(newOrderID, 1, routePath)
	eq(false, boolField(completedQuote, "executable"))
	ok(field(completedQuote, "error") != "", "completed order quote must explain ineligibility")
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)
	tokenFaucet(cur, fooPath, bobAddr)

	testing.SetRealm(aliceRealm)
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
		aliceAddr,
		"",
	)
}

func tokenFaucet(cur realm, tokenPath string, to address) {
	testing.SetRealm(adminRealm)
	const amount int64 = 5_000_000_000
	if tokenPath == fooPath {
		foo.Transfer(cross(cur), to, amount)
	} else if tokenPath == barPath {
		bar.Transfer(cross(cur), to, amount)
	}
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}

func assertConfig(feeBps string, minDuration string, maxDuration string, maxBatch string) {
	config := lo.GetConfigJSON()
	eq(feeBps, field(config, "executionFeeBps"))
	eq(minDuration, field(config, "minOrderDuration"))
	eq(maxDuration, field(config, "maxOrderDuration"))
	eq(maxBatch, field(config, "maxCleanupBatch"))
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

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}
