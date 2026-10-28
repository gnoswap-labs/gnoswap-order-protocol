// PKGPATH: gno.land/r/demo/main

package main

import (
	"strconv"
	"strings"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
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
	pf "gno.land/r/gnoswap/protocol_fee"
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
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	routerAddr, _   = access.GetAddress(prbac.ROLE_ROUTER.String())
	lpAddr          = testutils.TestAddress("limit-dynamic-lp")
	lpRealm         = testing.NewUserRealm(lpAddr)
	aliceAddr       = testutils.TestAddress("limit-dynamic-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("limit-dynamic-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	devopsAddr      = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	println("[SCENARIO] Keeper route selection changes as pools are added between partial fills")
	// Order creation does not require a pool; keep the injected route separate
	// from order creation so the keeper can select pools added later.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	foo.Transfer(cross(cur), aliceAddr, 30_000)
	bar.Transfer(cross(cur), aliceAddr, 30_000)

	testing.SetRealm(aliceRealm)
	bar.Approve(cross(cur), lo.Address(), 20_000)
	aliceBarBeforeOrder := bar.BalanceOf(aliceAddr)
	barEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), barPath, fooPath,
		20_000, 1, 0, time.Now().Unix()+3600,
	)

	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), barPath, fooPath, fee10000,
		gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)
	eq(uint64(1), orderID)
	eq(aliceBarBeforeOrder-20_000, bar.BalanceOf(aliceAddr))
	eq(barEscrowBefore+20_000, bar.BalanceOf(lo.Address()))
	order := lo.GetOrder(orderID)
	eq(barPath, order.TokenIn())
	eq(fooPath, order.TokenOut())

	shallowPath := setupPool(cur, fee500, "100000")
	deepPath := setupPool(cur, fee3000, "10000000")
	shallowRouteArr := barPath + ":" + fooPath + ":500"
	shallowOutput := dryOutput(barPath, fooPath, 10000, shallowPath)
	deepOutput := dryOutput(barPath, fooPath, 10000, deepPath)
	ok(deepOutput > shallowOutput, "deep fee-3000 pool must quote more than shallow fee-500")
	println("[INFO] initial available route quotes: shallow", shallowOutput, "deep", deepOutput)

	testing.SetRealm(keeperRealm)
	// The keeper explicitly selects the lower-output pool despite the better alternative.
	ok(shallowOutput < deepOutput, "the selected route is the supplied lower-output pool")

	aliceBarBeforeFill1 := bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill1 := foo.BalanceOf(aliceAddr)
	devopsFooBefore := foo.BalanceOf(devopsAddr)
	keeperFooBefore := foo.BalanceOf(keeperAddr)
	protocolFeeFooBefore := foo.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingFooBefore := feeAccruedByProtocolFee(fooPath)
	actualInput1, routerOutput1 := lo.ExecuteOrder(cross(cur), orderID, 10000, shallowRouteArr, "100")
	eq(int64(10000), actualInput1)
	eq(shallowOutput, routerOutput1)
	fee1 := feeFor(routerOutput1, 50)

	eq(aliceBarBeforeFill1, bar.BalanceOf(aliceAddr))
	eq(aliceFooBeforeFill1+routerOutput1-fee1, foo.BalanceOf(aliceAddr))
	eq(devopsFooBefore, foo.BalanceOf(devopsAddr))
	eq(keeperFooBefore, foo.BalanceOf(keeperAddr))
	ok(foo.BalanceOf(protocolFeeAddr)-protocolFeeFooBefore >= fee1,
		"protocol_fee must receive the Limit execution fee")
	ok(feeAccruedByProtocolFee(fooPath)-protocolFeeAccountingFooBefore >= fee1,
		"protocol_fee must account for the Limit execution fee")
	eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(fooPath))
	eq(barEscrowBefore+10000, bar.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(orderID).Status(time.Now().Unix()))
	println("[INFO] first partial fill: input 10000 gross", routerOutput1, "fee", fee1, "owner net delta", foo.BalanceOf(aliceAddr)-aliceFooBeforeFill1, "remaining", lo.GetOrder(orderID).RemainingInput())

	// A new pool appears after the first partial fill. The next keeper call
	// selects it explicitly, proving route choice is per execution.
	newBestPath := setupPool(cur, fee100, "10000000")
	newBestRouteArr := barPath + ":" + fooPath + ":100"
	newBestOutput := dryOutput(barPath, fooPath, 10000, newBestPath)
	deepOutput = dryOutput(barPath, fooPath, 10000, deepPath)
	shallowOutput = dryOutput(barPath, fooPath, 10000, shallowPath)
	ok(newBestOutput > deepOutput && newBestOutput > shallowOutput,
		"new fee-100 pool must quote more than the previously available pools")
	println("[EXPECTED] newly added pool quote exceeds both prior choices:", newBestOutput, deepOutput, shallowOutput)

	orderSnapshot := *lo.GetOrder(orderID)
	eq(plimit.OrderStatusPartiallyFilled, orderSnapshot.Status(time.Now().Unix()))
	eq(int64(10000), orderSnapshot.FilledInput())
	eq(int64(10000), orderSnapshot.RemainingInput())
	eq(routerOutput1, orderSnapshot.GrossOutput())
	eq(fee1, orderSnapshot.ExecutionFee())

	aliceBarBeforeFill2 := bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill2 := foo.BalanceOf(aliceAddr)

	testing.SetRealm(keeperRealm)

	actualInput2, routerOutput2 := lo.ExecuteOrder(cross(cur), orderID, 10000, newBestRouteArr, "100")
	eq(int64(10000), actualInput2)

	totalOutput := routerOutput1 + routerOutput2
	totalFee := feeFor(totalOutput, 50)
	fee2 := totalFee - fee1

	eq(aliceBarBeforeFill2, bar.BalanceOf(aliceAddr))
	eq(aliceFooBeforeFill2+routerOutput2-fee2, foo.BalanceOf(aliceAddr))
	ok(foo.BalanceOf(protocolFeeAddr)-protocolFeeFooBefore >= totalFee,
		"protocol_fee must receive the cumulative Limit execution fee")
	ok(feeAccruedByProtocolFee(fooPath)-protocolFeeAccountingFooBefore >= totalFee,
		"protocol_fee must account for the cumulative Limit execution fee")
	eq(devopsFooBefore, foo.BalanceOf(devopsAddr))
	eq(keeperFooBefore, foo.BalanceOf(keeperAddr))
	eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(fooPath))
	eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(true, lo.GetOrder(orderID) == nil)
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	eq(false, orders.Has(plimit.OrderKey(orderID)))
	eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	eq(int64(10000), orderSnapshot.FilledInput())
	eq(int64(10000), orderSnapshot.RemainingInput())
	eq(routerOutput1, orderSnapshot.GrossOutput())
	eq(fee1, orderSnapshot.ExecutionFee())
	println("[INFO] second fill selected the newly added pool: gross", routerOutput2, "cumulative gross", totalOutput, "cumulative fee", totalFee, "owner net delta", foo.BalanceOf(aliceAddr)-aliceFooBeforeFill1, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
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

func feeFor(cumulativeOutput int64, executionFeeBps int64) int64 {
	return cumulativeOutput * executionFeeBps / 10000
}
func feeAccruedByProtocolFee(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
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

// Output:
// [SCENARIO] Keeper route selection changes as pools are added between partial fills
// [INFO] initial available route quotes: shallow 9549 deep 9951
// [INFO] first partial fill: input 10000 gross 9549 fee 47 owner net delta 9502 remaining 10000
// [EXPECTED] newly added pool quote exceeds both prior choices: 9980 9951 8759
// [INFO] second fill selected the newly added pool: gross 9980 cumulative gross 19529 cumulative fee 97 owner net delta 19432 live indexes 0 0
