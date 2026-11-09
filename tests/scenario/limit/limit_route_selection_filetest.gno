// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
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
	adminAddr, _                   = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm                     = testing.NewUserRealm(adminAddr)
	poolAddr, _                    = access.GetAddress(prbac.ROLE_POOL.String())
	routerAddr, _                  = access.GetAddress(prbac.ROLE_ROUTER.String())
	lpAddr                         = testutils.TestAddress("limit-dynamic-lp")
	lpRealm                        = testing.NewUserRealm(lpAddr)
	aliceAddr                      = testutils.TestAddress("limit-dynamic-alice")
	aliceRealm                     = testing.NewUserRealm(aliceAddr)
	keeperAddr                     = testutils.TestAddress("limit-dynamic-keeper")
	keeperRealm                    = testing.NewUserRealm(keeperAddr)
	devopsAddr                     = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr                = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath                        = "gno.land/r/onbloc/foo.FOO"
	barPath                        = "gno.land/r/onbloc/bar.BAR"
	orderID                        uint64
	shallowPath                    string
	deepPath                       string
	newBestPath                    string
	shallowRouteArr                string
	newBestRouteArr                string
	shallowOutput                  int64
	deepOutput                     int64
	newBestOutput                  int64
	aliceBarBeforeOrder            int64
	barEscrowBefore                int64
	protocolFeeFooBefore           int64
	protocolFeeAccountingFooBefore int64
	devopsFooBefore                int64
	keeperFooBefore                int64
	firstOutput                    int64
	firstFee                       int64
	orderSnapshot                  plimit.Order
	aliceBarBeforeFill2            int64
	aliceFooBeforeFill2            int64
)

func main(cur realm) {
	setupRouteSelection(cur)
	createRouteSelectionOrder(cur)
	executeShallowRoute(cur)
	addBestRoute(cur)
	executeNewBestRoute(cur)
	checkRouteSelectionFinal()
	println("[SCENARIO] done")
}

func setupRouteSelection(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "owner")
	h.RegisterName(keeperAddr, "keeper")

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	router.SetSwapFee(cross(cur), 0)
	h.Eq(uint64(0), router.GetSwapFee())
	foo.Transfer(cross(cur), aliceAddr, 30_000)
	bar.Transfer(cross(cur), aliceAddr, 30_000)
	testing.SetRealm(aliceRealm)
}

func createRouteSelectionOrder(cur realm) {
	println("[SCENARIO] 1. Create a Limit order before the keeper's route choices are available")

	bar.Approve(cross(cur), lo.Address(), 20_000)
	aliceBarBeforeOrder = bar.BalanceOf(aliceAddr)
	barEscrowBefore = bar.BalanceOf(lo.Address())
	orderID = h.Create(
		0, cur, barPath, fooPath, 20_000, 1, 0, time.Now().Unix()+3600,
	)

	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), barPath, fooPath, fee10000,
		gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)
	h.Eq(uint64(1), orderID)
	h.Eq(aliceBarBeforeOrder-20_000, bar.BalanceOf(aliceAddr))
	h.Eq(barEscrowBefore+20_000, bar.BalanceOf(lo.Address()))
	order := lo.GetOrder(orderID)
	h.Eq(barPath, order.TokenIn())
	h.Eq(fooPath, order.TokenOut())
	h.Detail("route selection", "order creation does not require a pool")
	h.PrintConfig()

	shallowPath = setupPool(cur, fee500, "100000")
	deepPath = setupPool(cur, fee3000, "10000000")
	shallowRouteArr = barPath + ":" + fooPath + ":500"
	shallowOutput = dryOutput(barPath, fooPath, 10000, shallowPath)
	deepOutput = dryOutput(barPath, fooPath, 10000, deepPath)
	h.Ok(deepOutput > shallowOutput, "deep fee-3000 pool must quote more than shallow fee-500")
	h.Info("Available direct-route quotes")
	h.Detail("shallow", shallowPath+" -> "+h.Amount(shallowOutput, fooPath))
	h.Detail("deep", deepPath+" -> "+h.Amount(deepOutput, fooPath))

	println()
}

func executeShallowRoute(cur realm) {
	println("[SCENARIO] 2. Keeper selects the lower-output shallow route for the first partial fill")
	testing.SetRealm(keeperRealm)
	// The keeper explicitly selects the lower-output pool despite the better alternative.
	h.Ok(shallowOutput < deepOutput, "the selected route is the supplied lower-output pool")

	aliceBarBeforeFill1 := bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill1 := foo.BalanceOf(aliceAddr)
	devopsFooBefore = foo.BalanceOf(devopsAddr)
	keeperFooBefore = foo.BalanceOf(keeperAddr)
	protocolFeeFooBefore = foo.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingFooBefore = feeAccruedByProtocolFee(fooPath)
	actualInput1, routerOutput1 := h.Execute(0, cur, orderID, 10000, shallowRouteArr, "0")
	h.Eq(int64(10000), actualInput1)
	h.Eq(shallowOutput, routerOutput1)
	firstOutput = routerOutput1
	firstFee = h.FeeFor(routerOutput1, lo.GetOrder(orderID).ExecutionFeeRate())

	h.Eq(aliceBarBeforeFill1, bar.BalanceOf(aliceAddr))
	h.Eq(aliceFooBeforeFill1+routerOutput1-firstFee, foo.BalanceOf(aliceAddr))
	h.Eq(devopsFooBefore, foo.BalanceOf(devopsAddr))
	h.Eq(keeperFooBefore, foo.BalanceOf(keeperAddr))
	h.Ok(foo.BalanceOf(protocolFeeAddr)-protocolFeeFooBefore >= firstFee, "protocol_fee must receive the Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(fooPath)-protocolFeeAccountingFooBefore >= firstFee, "protocol_fee must account for the Limit execution fee")
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(barEscrowBefore+10000, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(orderID).Status(time.Now().Unix()))

	println()
}

func addBestRoute(cur realm) {
	// A new pool appears after the first partial fill. The next keeper call
	// selects it explicitly, proving route choice is per execution.
	println("[SCENARIO] 3. Add a new best pool and compare its quote with both prior routes")

	newBestPath = setupPool(cur, fee100, "10000000")
	newBestRouteArr = barPath + ":" + fooPath + ":100"
	newBestOutput = dryOutput(barPath, fooPath, 10000, newBestPath)
	deepOutput = dryOutput(barPath, fooPath, 10000, deepPath)
	shallowOutput = dryOutput(barPath, fooPath, 10000, shallowPath)
	h.Ok(newBestOutput > deepOutput && newBestOutput > shallowOutput, "new fee-100 pool must quote more than the previously available pools")
	h.Info("New route quote after pool addition")
	h.Detail("new best", newBestPath+" -> "+h.Amount(newBestOutput, fooPath))
	h.Detail("previous deep", deepPath+" -> "+h.Amount(deepOutput, fooPath))
	h.Detail("previous shallow", shallowPath+" -> "+h.Amount(shallowOutput, fooPath))

	orderSnapshot = *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, orderSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(10000), orderSnapshot.FilledInput())
	h.Eq(int64(10000), orderSnapshot.RemainingInput())
	h.Eq(firstOutput, orderSnapshot.GrossOutput())
	h.Eq(firstFee, orderSnapshot.ExecutionFee())

	aliceBarBeforeFill2 = bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill2 = foo.BalanceOf(aliceAddr)

	println()
}

func executeNewBestRoute(cur realm) {
	println("[SCENARIO] 4. Keeper selects the new pool for the second fill and completes the order")

	testing.SetRealm(keeperRealm)

	actualInput2, routerOutput2 := h.Execute(0, cur, orderID, 10000, newBestRouteArr, "0")
	h.Eq(int64(10000), actualInput2)

	totalOutput := firstOutput + routerOutput2
	totalFee := h.FeeFor(totalOutput, orderSnapshot.ExecutionFeeRate())
	fee2 := totalFee - firstFee

	h.Eq(aliceBarBeforeFill2, bar.BalanceOf(aliceAddr))
	h.Eq(aliceFooBeforeFill2+routerOutput2-fee2, foo.BalanceOf(aliceAddr))
	h.Ok(foo.BalanceOf(protocolFeeAddr)-protocolFeeFooBefore >= totalFee, "protocol_fee must receive the cumulative Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(fooPath)-protocolFeeAccountingFooBefore >= totalFee, "protocol_fee must account for the cumulative Limit execution fee")
	h.Eq(devopsFooBefore, foo.BalanceOf(devopsAddr))
	h.Eq(keeperFooBefore, foo.BalanceOf(keeperAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(false, orders.Has(plimit.OrderKey(orderID)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Eq(int64(10000), orderSnapshot.FilledInput())
	h.Eq(int64(10000), orderSnapshot.RemainingInput())
	h.Eq(firstOutput, orderSnapshot.GrossOutput())
	h.Eq(firstFee, orderSnapshot.ExecutionFee())
	h.Detail("selected route", newBestRouteArr)

	println()
}

func checkRouteSelectionFinal() {
	h.Eq(int64(0), bar.Allowance(aliceAddr, lo.Address()))
}

// setupPool creates a direct pool at tick 0 and adds liquidity from the LP realm.
func setupPool(cur realm, fee uint32, amount string) string {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur),
		barPath,
		fooPath,
		fee,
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

	h.Eq(intToString(amount), amountIn)

	return parseInt(amountOut)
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

// Output:
// [SCENARIO] 1. Create a Limit order before the keeper's route choices are available
// [INFO] CreateOrder by owner
//     input   : BAR -> FOO, deposit 20000 BAR, minimum output 1 FOO
//     debited : 20000 BAR from owner
//     order   : #1 by owner, BAR -> FOO, OPEN
//     terms   : 20000 BAR for 1 FOO, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 BAR, refunded 0 BAR, remaining 20000 BAR
//     output  : gross 0 FOO, execution fee 0 FOO, owner net 0 FOO
//     indexes : 1 global, 1 owner entries
//     escrow  : 20000 BAR, 0 FOO
//     pending : 0 BAR / 0 FOO execution fees
//     route selection: order creation does not require a pool
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [INFO] Available direct-route quotes
//     shallow : gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500 -> 9563 FOO
//     deep    : gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000 -> 9965 FOO
//
// [SCENARIO] 2. Keeper selects the lower-output shallow route for the first partial fill
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 10000 BAR, route gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500, sqrt price limit 0
//     fill    : sold 10000 BAR, pool output 9563 FOO, execution fee 14 FOO
//     owner   : paid 9549 FOO to owner, input refund 0 BAR
//     total   : filled 10000 BAR, pool output 9563 FOO, execution fee 14 FOO, remaining 10000 BAR
//     order   : #1 by owner, BAR -> FOO, PARTIALLY_FILLED
//     terms   : 20000 BAR for 1 FOO, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 10000 BAR, refunded 0 BAR, remaining 10000 BAR
//     output  : gross 9563 FOO, execution fee 14 FOO, owner net 9549 FOO
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 BAR, 0 FOO
//     pending : 0 BAR / 0 FOO execution fees
//
// [SCENARIO] 3. Add a new best pool and compare its quote with both prior routes
// [INFO] New route quote after pool addition
//     new best: gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:100 -> 9994 FOO
//     previous deep: gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000 -> 9965 FOO
//     previous shallow: gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500 -> 8772 FOO
//
// [SCENARIO] 4. Keeper selects the new pool for the second fill and completes the order
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 10000 BAR, route gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:100, sqrt price limit 0
//     fill    : sold 10000 BAR, pool output 9994 FOO, execution fee 15 FOO
//     owner   : paid 9979 FOO to owner, input refund 0 BAR
//     total   : filled 20000 BAR, pool output 19557 FOO, execution fee 29 FOO, remaining 0 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 BAR, 0 FOO
//     pending : 0 BAR / 0 FOO execution fees
//     selected route: gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:100
//
// [SCENARIO] done
