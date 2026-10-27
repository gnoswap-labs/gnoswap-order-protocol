// PKGPATH: gno.land/r/demo/main

package main

import (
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
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	router "gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var t = &testing.T{}

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	routerAddr, _   = access.GetAddress(prbac.ROLE_ROUTER.String())
	aliceAddr       = testutils.TestAddress("slippage-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	bobAddr         = testutils.TestAddress("slippage-bob")
	bobRealm        = testing.NewUserRealm(bobAddr)
	keeperAddr      = testutils.TestAddress("slippage-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	devopsAddr      = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	forwardRouteArr := fooPath + ":" + barPath + ":500"

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bar.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	devopsBarBefore := bar.BalanceOf(devopsAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingBarBefore := feeAccruedByProtocolFee(barPath)
	barEscrowBefore := bar.BalanceOf(lo.Address())
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	slippageOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		10000, 9500, 100, time.Now().Unix()+86400,
	)
	eq(uint64(1), slippageOrderID)
	eq(aliceFooBefore-10000, foo.BalanceOf(aliceAddr))
	order := lo.GetOrder(slippageOrderID)
	eq(int64(10000), order.AmountIn())
	eq(int64(9500), order.MinAmountOut())
	eq(int64(100), order.SlippageBps())
	eq(fooPath, order.TokenIn())
	eq(barPath, order.TokenOut())
	eq(int64(50), order.FeeBps())
	testing.SetRealm(keeperRealm)
	actualInput, routerNetOutput := lo.ExecuteOrder(cross(cur), slippageOrderID, 10000, forwardRouteArr, "100")
	eq(int64(10000), actualInput)
	fee := feeFor(routerNetOutput, 50)
	ok(routerNetOutput-fee >= 9405, "owner must receive the 9,405 slippage-adjusted minimum after execution fee")
	eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	ok(bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore >= fee,
		"protocol_fee must receive the Limit execution fee")
	ok(feeAccruedByProtocolFee(barPath)-protocolFeeAccountingBarBefore >= fee,
		"protocol_fee must account for the Limit execution fee")
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(aliceFooBefore-10000, foo.BalanceOf(aliceAddr))
	eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))

	order = lo.GetOrder(slippageOrderID)
	eq("EXECUTED", order.Status().String())
	eq(int64(50), order.FeeBps())
	eq(int64(10000), order.FilledInput())
	eq(routerNetOutput, order.GrossOutput())
	eq(fee, order.ExecutionFee())
	eq(routerNetOutput-fee, order.GrossOutput()-order.ExecutionFee())
	testing.SetRealm(aliceRealm)
	aliceFooBeforeReverse := foo.BalanceOf(aliceAddr)
	aliceBarBeforeReverse := bar.BalanceOf(aliceAddr)
	devopsFooBeforeReverse := foo.BalanceOf(devopsAddr)
	keeperFooBeforeReverse := foo.BalanceOf(keeperAddr)
	barEscrowBeforeReverse := bar.BalanceOf(lo.Address())
	protocolFeeFooBeforeReverse := foo.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingFooBeforeReverse := feeAccruedByProtocolFee(fooPath)
	fooEscrowBeforeReverse := foo.BalanceOf(lo.Address())
	reverseOrderID := lo.CreateOrder(
		cross(cur), barPath, fooPath,
		1000, 900, 100, time.Now().Unix()+86400,
	)
	eq(uint64(2), reverseOrderID)
	eq(aliceBarBeforeReverse-1000, bar.BalanceOf(aliceAddr))
	reverseRouteArr := barPath + ":" + fooPath + ":500"
	testing.SetRealm(keeperRealm)
	reverseInput, reverseRouterOutput := lo.ExecuteOrder(cross(cur), reverseOrderID, 1000, reverseRouteArr, "100")
	eq(int64(1000), reverseInput)
	reverseFee := feeFor(reverseRouterOutput, 50)
	ok(reverseRouterOutput-reverseFee >= 891, "reverse-direction owner output must meet the 891 slippage-adjusted minimum")
	eq(aliceFooBeforeReverse+reverseRouterOutput-reverseFee, foo.BalanceOf(aliceAddr))
	eq(devopsFooBeforeReverse, foo.BalanceOf(devopsAddr))
	eq(keeperFooBeforeReverse, foo.BalanceOf(keeperAddr))
	ok(foo.BalanceOf(protocolFeeAddr)-protocolFeeFooBeforeReverse >= reverseFee,
		"protocol_fee must receive the reverse Limit execution fee")
	ok(feeAccruedByProtocolFee(fooPath)-protocolFeeAccountingFooBeforeReverse >= reverseFee,
		"protocol_fee must account for the reverse Limit execution fee")
	eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(fooPath))
	eq(fooEscrowBeforeReverse, foo.BalanceOf(lo.Address()))
	eq(barEscrowBeforeReverse, bar.BalanceOf(lo.Address()))

	order = lo.GetOrder(reverseOrderID)
	eq("EXECUTED", order.Status().String())
	eq(int64(50), order.FeeBps())
	eq(int64(1000), order.FilledInput())
	eq(reverseRouterOutput, order.GrossOutput())
	eq(reverseFee, order.ExecutionFee())
	testing.SetRealm(aliceRealm)
	fooBeforeExactOrder := foo.BalanceOf(aliceAddr)
	exactOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		10000, 9500, 0, time.Now().Unix()+86400,
	)
	eq(uint64(3), exactOrderID)
	eq(fooBeforeExactOrder-10000, foo.BalanceOf(aliceAddr))

	tokenFaucet(cur, fooPath, bobAddr)
	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), routerAddr, maxApprove)
	router.ExactInSingleSwapRoute(
		cross(cur),
		fooPath,
		barPath,
		"5000000",
		fooPath+":"+barPath+":500",
		"1",
		"0",
		time.Now().Unix()+300,
		"",
	)

	eq(int64(10000), lo.GetOrder(exactOrderID).RemainingInput())
	// revive catches the Router minimum-output abort but does not roll back VM state;
	// the node lifecycle checks transaction-layer escrow/order/refund rollback.
	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ROUTER-001]", func() {
		lo.ExecuteOrder(cross(cur), exactOrderID, 10000, forwardRouteArr, "100")
	})
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}
func feeAccruedByProtocolFee(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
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
		-50000,
		50000,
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
