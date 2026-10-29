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
	println("[SCENARIO] 1. Create a Limit order before the keeper's route choices are available")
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
	h.Eq(uint64(1), orderID)
	h.Eq(aliceBarBeforeOrder-20_000, bar.BalanceOf(aliceAddr))
	h.Eq(barEscrowBefore+20_000, bar.BalanceOf(lo.Address()))
	order := lo.GetOrder(orderID)
	h.Eq(barPath, order.TokenIn())
	h.Eq(fooPath, order.TokenOut())
	h.Info("route-selection order created", "order_id", orderID, "input_token", barPath, "output_token", fooPath, "making_amount", order.MakingAmount(), "minimum_output", order.TakingAmount(), "execution_fee_rate_bps", order.ExecutionFeeRate(), "owner_input_debit", aliceBarBeforeOrder-bar.BalanceOf(aliceAddr), "input_escrow", bar.BalanceOf(lo.Address()), "remaining_input", order.RemainingInput(), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintConfig()
	h.PrintEscrow()

	shallowPath := setupPool(cur, fee500, "100000")
	deepPath := setupPool(cur, fee3000, "10000000")
	shallowRouteArr := barPath + ":" + fooPath + ":500"
	shallowOutput := dryOutput(barPath, fooPath, 10000, shallowPath)
	deepOutput := dryOutput(barPath, fooPath, 10000, deepPath)
	h.Ok(deepOutput > shallowOutput, "deep fee-3000 pool must quote more than shallow fee-500")
	h.Info("available direct-route quotes", "shallow_route", shallowPath, "shallow_output", shallowOutput, "deep_route", deepPath, "deep_output", deepOutput)

	println("[SCENARIO] 2. Keeper selects the lower-output shallow route for the first partial fill")
	testing.SetRealm(keeperRealm)
	// The keeper explicitly selects the lower-output pool despite the better alternative.
	h.Ok(shallowOutput < deepOutput, "the selected route is the supplied lower-output pool")

	aliceBarBeforeFill1 := bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill1 := foo.BalanceOf(aliceAddr)
	devopsFooBefore := foo.BalanceOf(devopsAddr)
	keeperFooBefore := foo.BalanceOf(keeperAddr)
	protocolFeeFooBefore := foo.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingFooBefore := feeAccruedByProtocolFee(fooPath)
	actualInput1, routerOutput1 := lo.ExecuteOrder(cross(cur), orderID, 10000, shallowRouteArr, "100")
	h.Eq(int64(10000), actualInput1)
	h.Eq(shallowOutput, routerOutput1)
	fee1 := h.FeeFor(routerOutput1, lo.GetOrder(orderID).ExecutionFeeRate())

	h.Eq(aliceBarBeforeFill1, bar.BalanceOf(aliceAddr))
	h.Eq(aliceFooBeforeFill1+routerOutput1-fee1, foo.BalanceOf(aliceAddr))
	h.Eq(devopsFooBefore, foo.BalanceOf(devopsAddr))
	h.Eq(keeperFooBefore, foo.BalanceOf(keeperAddr))
	h.Ok(foo.BalanceOf(protocolFeeAddr)-protocolFeeFooBefore >= fee1, "protocol_fee must receive the Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(fooPath)-protocolFeeAccountingFooBefore >= fee1, "protocol_fee must account for the Limit execution fee")
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(barEscrowBefore+10000, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(orderID).Status(time.Now().Unix()))
	h.Info("first partial fill selected shallow route", "order_id", orderID, "route", shallowRouteArr, "input", actualInput1, "gross_output", routerOutput1, "execution_fee", fee1, "owner_net_delta", foo.BalanceOf(aliceAddr)-aliceFooBeforeFill1, "remaining_input", lo.GetOrder(orderID).RemainingInput(), "input_escrow", bar.BalanceOf(lo.Address())-barEscrowBefore, "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	// A new pool appears after the first partial fill. The next keeper call
	// selects it explicitly, proving route choice is per execution.
	println("[SCENARIO] 3. Add a new best pool and compare its quote with both prior routes")

	newBestPath := setupPool(cur, fee100, "10000000")
	newBestRouteArr := barPath + ":" + fooPath + ":100"
	newBestOutput := dryOutput(barPath, fooPath, 10000, newBestPath)
	deepOutput = dryOutput(barPath, fooPath, 10000, deepPath)
	shallowOutput = dryOutput(barPath, fooPath, 10000, shallowPath)
	h.Ok(newBestOutput > deepOutput && newBestOutput > shallowOutput, "new fee-100 pool must quote more than the previously available pools")
	h.Info("new route quote after pool addition", "new_best_route", newBestPath, "new_best_output", newBestOutput, "previous_deep_output", deepOutput, "previous_shallow_output", shallowOutput)

	orderSnapshot := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, orderSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(10000), orderSnapshot.FilledInput())
	h.Eq(int64(10000), orderSnapshot.RemainingInput())
	h.Eq(routerOutput1, orderSnapshot.GrossOutput())
	h.Eq(fee1, orderSnapshot.ExecutionFee())

	println("[SCENARIO] 4. Keeper selects the new pool for the second fill and completes the order")

	aliceBarBeforeFill2 := bar.BalanceOf(aliceAddr)
	aliceFooBeforeFill2 := foo.BalanceOf(aliceAddr)

	testing.SetRealm(keeperRealm)

	actualInput2, routerOutput2 := lo.ExecuteOrder(cross(cur), orderID, 10000, newBestRouteArr, "100")
	h.Eq(int64(10000), actualInput2)

	totalOutput := routerOutput1 + routerOutput2
	totalFee := h.FeeFor(totalOutput, orderSnapshot.ExecutionFeeRate())
	fee2 := totalFee - fee1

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
	h.Eq(routerOutput1, orderSnapshot.GrossOutput())
	h.Eq(fee1, orderSnapshot.ExecutionFee())
	h.Info("second fill selected newly added pool", "order_id", orderID, "route", newBestRouteArr, "input", actualInput2, "gross_output", routerOutput2, "incremental_fee", fee2, "cumulative_gross", totalOutput, "cumulative_fee", totalFee, "owner_net_delta", foo.BalanceOf(aliceAddr)-aliceFooBeforeFill1, "input_escrow", bar.BalanceOf(lo.Address())-barEscrowBefore, "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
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
// [INFO] route-selection order created order_id=1 input_token=gno.land/r/onbloc/bar.BAR output_token=gno.land/r/onbloc/foo.FOO making_amount=20000 minimum_output=1 execution_fee_rate_bps=15 owner_input_debit=20000 input_escrow=20000 remaining_input=20000 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d35k66t594j8jmnpd45kxttpd35kxe2lanjvj5 pair=BAR>FOO status=OPEN making=20000 taking=1 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=20000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] escrow FOO=0 BAR=20000 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] available direct-route quotes shallow_route=gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500 shallow_output=9549 deep_route=gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000 deep_output=9951
// [SCENARIO] 2. Keeper selects the lower-output shallow route for the first partial fill
// [INFO] first partial fill selected shallow route order_id=1 route=gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500 input=10000 gross_output=9549 execution_fee=14 owner_net_delta=9535 remaining_input=10000 input_escrow=10000 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d35k66t594j8jmnpd45kxttpd35kxe2lanjvj5 pair=BAR>FOO status=PARTIALLY_FILLED making=20000 taking=1 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=10000 refunded=0 remaining=10000 gross=9549 executionFee=14 ownerNet=9535 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=0 BAR=10000 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Add a new best pool and compare its quote with both prior routes
// [INFO] new route quote after pool addition new_best_route=gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:100 new_best_output=9980 previous_deep_output=9951 previous_shallow_output=8759
// [SCENARIO] 4. Keeper selects the new pool for the second fill and completes the order
// [INFO] second fill selected newly added pool order_id=1 route=gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:100 input=10000 gross_output=9980 incremental_fee=15 cumulative_gross=19529 cumulative_fee=29 owner_net_delta=19500 input_escrow=0 live_global_index=0 live_owner_index=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
