// PKGPATH: gno.land/r/demo/main

package main

import (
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
	aliceAddr    = testutils.TestAddress("alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	devopsAddr   = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	devopsBarBefore := bar.BalanceOf(devopsAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	escrowBefore := foo.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	eq(uint64(1), orderID)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+1000, foo.BalanceOf(lo.Address()))
	createdOrderJSON := lo.GetOrderJSON(orderID)
	if strings.Contains(createdOrderJSON, `"poolPath"`) {
		panic("order JSON must not include a fixed pool path")
	}
	eq("1000", field(createdOrderJSON, "amountIn"))
	eq("900", field(createdOrderJSON, "minAmountOut"))
	eq("0", field(createdOrderJSON, "slippageBps"))
	eq(fooPath, field(createdOrderJSON, "tokenIn"))
	eq(barPath, field(createdOrderJSON, "tokenOut"))
	eq("50", field(createdOrderJSON, "feeBps"))
	eq(devopsAddr.String(), field(createdOrderJSON, "feeRecipient"))

	testing.SetRealm(bobRealm)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-017]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+1000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(keeperRealm)
	actualInput, routerNetOutput := lo.ExecuteOrder(cross(cur), orderID, 400)
	eq(int64(400), actualInput)
	fee := feeFor(routerNetOutput, 50)
	eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore+fee, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+600, foo.BalanceOf(lo.Address()))

	testing.SetRealm(aliceRealm)
	refundIn := lo.CancelOrder(cross(cur), orderID)
	eq(int64(600), refundIn)
	eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	eq(escrowBefore, foo.BalanceOf(lo.Address()))
	eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore+fee, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	orderJSON := lo.GetOrderJSON(orderID)
	eq("CANCELLED", field(orderJSON, "status"))
	eq("400", field(orderJSON, "filledInput"))
	eq("600", field(orderJSON, "refundedInput"))
	eq("0", field(orderJSON, "remainingInput"))
	eq(strconvFormatInt(routerNetOutput), field(orderJSON, "grossOutput"))
	eq(strconvFormatInt(fee), field(orderJSON, "executionFee"))
	eq("1", lo.GetOrderIDsByOwner(aliceAddr, 0, 10))
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-019]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore+fee, bar.BalanceOf(devopsAddr))
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)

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
		"1000000",
		"1000000",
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

func strconvFormatInt(value int64) string {
	return ufmt.Sprintf("%d", value)
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}
