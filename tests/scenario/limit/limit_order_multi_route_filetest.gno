// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"strconv"
	"strings"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/p/nt/grc20/v0"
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
	"gno.land/r/nt/grc20reg/v0"
)

const (
	multiRouteFeeTier          uint32 = 500
	multiRouteMaxApprove       int64  = 9223372036854775806
	multiRouteExecutionFeeRate int64  = 50
	multiRouteAmount           int64  = 10001
)

var (
	multiRouteAdminAddr       = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	multiRouteAdminRealm      = testing.NewUserRealm(multiRouteAdminAddr)
	multiRoutePoolAddr        = access.MustGetAddress(prbac.ROLE_POOL.String())
	multiRouteRouterAddr      = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	multiRouteLPAddr          = testutils.TestAddress("mr-lp")
	multiRouteLPRealm         = testing.NewUserRealm(multiRouteLPAddr)
	multiRouteOwnerAddr       = testutils.TestAddress("mr-owner")
	multiRouteOwnerRealm      = testing.NewUserRealm(multiRouteOwnerAddr)
	multiRouteKeeperAddr      = testutils.TestAddress("mr-keeper")
	multiRouteKeeperRealm     = testing.NewUserRealm(multiRouteKeeperAddr)
	multiRouteProtocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	multiRouteDevopsAddr      = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	alpha                     *grc20.Token
	alphaLedger               *grc20.PrivateLedger
	beta                      *grc20.Token
	gamma                     *grc20.Token
	delta                     *grc20.Token
	deltaLedger               *grc20.PrivateLedger
	alphaPath                 string
	betaPath                  string
	gammaPath                 string
	deltaPath                 string
	alphaBetaDeltaRoute       string
	alphaBetaGammaDeltaRoute  string
	alphaDeltaDirectRoute     string
	alphaGammaDeltaRoute      string
	allTokens                 []*grc20.Token
	orderID                   uint64
	directPoolMissing         bool
	ownerAlphaBeforeOrder     int64
	ownerDeltaBeforeOrder     int64
	ownerBetaBefore           int64
	ownerGammaBefore          int64
	routerCustodyBefore       []int64
	orderIntermediateBefore   []int64
	ownerOutputBefore         int64
	protocolFeeBefore         int64
	protocolFeeAccounting     int64
	devopsBefore              int64
	keeperBefore              int64
	cumulativeOutputAfterTwo  int64
	cumulativeFeeAfterTwo     int64
	partialSnapshot           plimit.Order
)

func main(cur realm) {
	setupMultiRoute(cur)
	createMultiRouteOrder(cur)
	executeTwoHopFill(cur)
	executeThreeHopFill(cur)
	executeSplitRouteCompletion(cur)
	checkMultiRoutePostconditions()
	println("[SCENARIO] done")
}

func setupMultiRoute(cur realm) {
	h.RegisterName(multiRouteAdminAddr, "admin")
	h.RegisterName(multiRouteOwnerAddr, "owner")
	h.RegisterName(multiRouteKeeperAddr, "keeper")

	var (
		betaLedger  *grc20.PrivateLedger
		gammaLedger *grc20.PrivateLedger
	)

	alpha, alphaLedger = grc20.NewToken("Limit Multi-route Alpha", "MRALPHA", 6, 0, cur)
	alphaPath = grc20reg.Register(cross(cur), alpha, "")
	beta, betaLedger = grc20.NewToken("Limit Multi-route Beta", "MRBETA", 6, 1, cur)
	betaPath = grc20reg.Register(cross(cur), beta, "")
	gamma, gammaLedger = grc20.NewToken("Limit Multi-route Gamma", "MRGAMMA", 6, 2, cur)
	gammaPath = grc20reg.Register(cross(cur), gamma, "")
	delta, deltaLedger = grc20.NewToken("Limit Multi-route Delta", "MRDELTA", 6, 3, cur)
	deltaPath = grc20reg.Register(cross(cur), delta, "")

	for _, ledger := range []*grc20.PrivateLedger{alphaLedger, betaLedger, gammaLedger, deltaLedger} {
		multiRouteMustMint(ledger, multiRouteOwnerAddr, 50_000)
		multiRouteMustMint(ledger, multiRouteLPAddr, 50_000_000)
	}

	// Seed two-hop, three-hop, and split routes. No Alpha/Delta pool exists yet.
	alphaBetaDeltaRoute = alphaPath + ":" + betaPath + ":500*POOL*" + betaPath + ":" + deltaPath + ":500"
	alphaBetaGammaDeltaRoute = alphaPath + ":" + betaPath + ":500*POOL*" + betaPath + ":" + gammaPath + ":500*POOL*" + gammaPath + ":" + deltaPath + ":500"
	alphaDeltaDirectRoute = alphaPath + ":" + deltaPath + ":500"
	alphaGammaDeltaRoute = alphaPath + ":" + gammaPath + ":500*POOL*" + gammaPath + ":" + deltaPath + ":500"

	multiRouteAddPool(cur, alphaPath, betaPath, alphaLedger, betaLedger)
	multiRouteAddPool(cur, betaPath, deltaPath, betaLedger, deltaLedger)
	multiRouteAddPool(cur, betaPath, gammaPath, betaLedger, gammaLedger)
	multiRouteAddPool(cur, gammaPath, deltaPath, gammaLedger, deltaLedger)
	multiRouteAddPool(cur, alphaPath, gammaPath, alphaLedger, gammaLedger)

	testing.SetRealm(multiRouteAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, multiRouteKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), multiRouteExecutionFeeRate)

	_, _, directErr := router.DrySwapRoute(
		alphaPath, deltaPath, "1000", "EXACT_IN", alphaDeltaDirectRoute, "100", "1",
	)
	h.Ok(directErr != nil && strings.Contains(directErr.Error(), "pool does not exist"), "fixture must have no direct Alpha/Delta pool before order creation")
	directPoolMissing = directErr != nil

	testing.SetRealm(multiRouteOwnerRealm)
	multiRouteApprove(cross(cur), alphaLedger, lo.Address(), multiRouteAmount)
}

func createMultiRouteOrder(cur realm) {
	println("[SCENARIO] 1. Create a registered factory-token order with multi-hop routes available")

	ownerAlphaBeforeOrder = alpha.BalanceOf(multiRouteOwnerAddr)
	ownerDeltaBeforeOrder = delta.BalanceOf(multiRouteOwnerAddr)
	orderID = h.Create(
		0, cur, alphaPath, deltaPath, multiRouteAmount, 1, 0, time.Now().Unix()+86400,
	)
	h.Eq(uint64(1), orderID)
	order := lo.GetOrder(orderID)
	h.Eq(multiRouteExecutionFeeRate, order.ExecutionFeeRate())
	h.Eq(ownerAlphaBeforeOrder-multiRouteAmount, alpha.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerDeltaBeforeOrder, delta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(int64(0), alpha.Allowance(multiRouteOwnerAddr, lo.Address()))
	h.Eq(alphaPath, order.TokenIn())
	h.Eq(deltaPath, order.TokenOut())
	h.Eq(int64(0), alpha.Allowance(lo.Address(), multiRouteRouterAddr))
	h.Detail("direct route", ufmt.Sprintf("pool available at creation: %t", !directPoolMissing))

	allTokens = []*grc20.Token{alpha, beta, gamma, delta}
	ownerBetaBefore = beta.BalanceOf(multiRouteOwnerAddr)
	ownerGammaBefore = gamma.BalanceOf(multiRouteOwnerAddr)
	routerCustodyBefore = multiRouteBalances(allTokens, []address{multiRouteRouterAddr})
	orderIntermediateBefore = multiRouteBalances(
		[]*grc20.Token{beta, gamma, delta}, []address{lo.Address()},
	)
	ownerOutputBefore = delta.BalanceOf(multiRouteOwnerAddr)
	protocolFeeBefore = delta.BalanceOf(multiRouteProtocolFeeAddr)
	protocolFeeAccounting = multiRouteFeeAccrued(deltaPath)
	devopsBefore = delta.BalanceOf(multiRouteDevopsAddr)
	keeperBefore = delta.BalanceOf(multiRouteKeeperAddr)

	println()
}

func executeTwoHopFill(cur realm) {
	println("[SCENARIO] 2. Keeper selects the two-hop route for the first partial fill")
	testing.SetRealm(multiRouteKeeperRealm)

	firstInput := int64(3001)
	quotedFirstOutput := multiRouteExpectedOutput(
		alphaPath, deltaPath, firstInput, alphaBetaDeltaRoute, "100",
	)
	firstSnapshot := *lo.GetOrder(orderID)
	actualFirstInput, actualFirstOutput := h.Execute(
		0, cur, orderID, firstInput, alphaBetaDeltaRoute, "100",
	)
	h.Eq(firstInput, actualFirstInput)
	h.Eq(quotedFirstOutput, actualFirstOutput)
	firstFee := h.FeeFor(firstSnapshot.GrossOutput()+actualFirstOutput, firstSnapshot.ExecutionFeeRate()) - firstSnapshot.ExecutionFee()
	h.Ok(firstFee > 0, "first multi-hop fill must charge an execution fee")
	h.Eq(ownerOutputBefore+actualFirstOutput-firstFee, delta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(firstFee, delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore)
	h.Eq(firstFee, multiRouteFeeAccrued(deltaPath)-protocolFeeAccounting)
	h.Eq(devopsBefore, delta.BalanceOf(multiRouteDevopsAddr))
	h.Eq(keeperBefore, delta.BalanceOf(multiRouteKeeperAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(deltaPath))
	multiRouteAssertNoSpenderAllowances()
	h.Eq(int64(7000), alpha.BalanceOf(lo.Address()))
	h.Eq(ownerBetaBefore, beta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerGammaBefore, gamma.BalanceOf(multiRouteOwnerAddr))
	multiRouteAssertEqualIntSlices(routerCustodyBefore, multiRouteBalances(allTokens, []address{multiRouteRouterAddr}))
	h.Eq(orderIntermediateBefore[0], beta.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateBefore[1], gamma.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateBefore[2], delta.BalanceOf(lo.Address()))
	h.Detail("intermediate custody", ufmt.Sprintf("MRBETA %d, MRGAMMA %d",
		beta.BalanceOf(lo.Address()), gamma.BalanceOf(lo.Address())))

	println()
}

func executeThreeHopFill(cur realm) {
	// The next keeper call uses a different route plan; all incremental fees
	// still accumulate in the same ProtocolFee collector.
	testing.SetRealm(multiRouteKeeperRealm)
	println("[SCENARIO] 3. Keeper switches to the three-hop route for the second partial fill")

	secondInput := int64(3001)
	secondRouterOutput := multiRouteExpectedOutput(
		alphaPath, deltaPath, secondInput, alphaBetaGammaDeltaRoute, "100",
	)
	secondSnapshot := *lo.GetOrder(orderID)
	protocolFeeBeforeSecond := delta.BalanceOf(multiRouteProtocolFeeAddr)
	protocolFeeAccountingBeforeSecond := multiRouteFeeAccrued(deltaPath)
	actualSecondInput, actualSecondOutput := h.Execute(
		0, cur, orderID, secondInput, alphaBetaGammaDeltaRoute, "100",
	)
	h.Eq(secondInput, actualSecondInput)
	h.Eq(secondRouterOutput, actualSecondOutput)
	cumulativeOutputAfterTwo = secondSnapshot.GrossOutput() + actualSecondOutput
	cumulativeFeeAfterTwo = h.FeeFor(cumulativeOutputAfterTwo, secondSnapshot.ExecutionFeeRate())
	secondFee := cumulativeFeeAfterTwo - secondSnapshot.ExecutionFee()
	h.Ok(secondFee > 0, "second multi-hop fill must charge its cumulative fee delta")
	h.Ok(secondFee != h.FeeFor(actualSecondOutput, multiRouteExecutionFeeRate), "second incremental fee must include the cumulative rounding carry")
	h.Eq(ownerOutputBefore+cumulativeOutputAfterTwo-cumulativeFeeAfterTwo, delta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(secondFee, delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBeforeSecond)
	h.Eq(cumulativeFeeAfterTwo, delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore)
	h.Eq(secondFee, multiRouteFeeAccrued(deltaPath)-protocolFeeAccountingBeforeSecond)
	h.Eq(cumulativeFeeAfterTwo, multiRouteFeeAccrued(deltaPath)-protocolFeeAccounting)
	h.Eq(devopsBefore, delta.BalanceOf(multiRouteDevopsAddr))
	h.Eq(keeperBefore, delta.BalanceOf(multiRouteKeeperAddr))
	multiRouteAssertNoSpenderAllowances()
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(deltaPath))
	h.Eq(int64(3999), alpha.BalanceOf(lo.Address()))
	h.Eq(ownerBetaBefore, beta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerGammaBefore, gamma.BalanceOf(multiRouteOwnerAddr))
	h.Detail("rounding carry", secondFee-h.FeeFor(actualSecondOutput, multiRouteExecutionFeeRate))
	h.Detail("cumulative fee", h.Amount(cumulativeFeeAfterTwo, deltaPath))

	order := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
	h.Eq(int64(6002), order.FilledInput())
	h.Eq(int64(3999), order.RemainingInput())
	h.Eq(cumulativeOutputAfterTwo, order.GrossOutput())
	h.Eq(cumulativeFeeAfterTwo, order.ExecutionFee())
	partialSnapshot = *order

	println()
}

func executeSplitRouteCompletion(cur realm) {
	// Add the direct pool only after the multi-hop fills. The final 3999 input
	// is split 70/30; 70% rounds down to 2799 and the Router assigns the 1200
	// remainder to route two. The direct and multi-hop routes use disjoint pools.
	println("[SCENARIO] 4. Add the direct pool and split the final input across routes")
	multiRouteAddPool(cur, alphaPath, deltaPath, alphaLedger, deltaLedger)
	testing.SetRealm(multiRouteKeeperRealm)

	thirdInput := int64(3999)
	splitRoutes := alphaDeltaDirectRoute + "," + alphaGammaDeltaRoute
	splitQuotes := "70,30"
	thirdRouterOutput := multiRouteExpectedOutput(
		alphaPath, deltaPath, thirdInput, splitRoutes, splitQuotes,
	)
	thirdSnapshot := *lo.GetOrder(orderID)
	protocolFeeBeforeThird := delta.BalanceOf(multiRouteProtocolFeeAddr)
	protocolFeeAccountingBeforeThird := multiRouteFeeAccrued(deltaPath)
	actualThirdInput, actualThirdOutput := h.Execute(
		0, cur, orderID, thirdInput, splitRoutes, splitQuotes,
	)
	h.Eq(thirdInput, actualThirdInput)
	h.Eq(thirdRouterOutput, actualThirdOutput)
	h.Eq(int64(0), alpha.BalanceOf(lo.Address()))

	cumulativeOutput := thirdSnapshot.GrossOutput() + actualThirdOutput
	cumulativeFee := h.FeeFor(cumulativeOutput, thirdSnapshot.ExecutionFeeRate())
	thirdFee := cumulativeFee - thirdSnapshot.ExecutionFee()
	h.Ok(thirdFee > 0, "split fill must charge its cumulative fee delta")
	h.Eq(ownerOutputBefore+cumulativeOutput-cumulativeFee, delta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(thirdFee, delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBeforeThird)
	h.Eq(cumulativeFee, delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore)
	h.Eq(thirdFee, multiRouteFeeAccrued(deltaPath)-protocolFeeAccountingBeforeThird)
	h.Eq(cumulativeFee, multiRouteFeeAccrued(deltaPath)-protocolFeeAccounting)
	h.Eq(devopsBefore, delta.BalanceOf(multiRouteDevopsAddr))
	h.Eq(keeperBefore, delta.BalanceOf(multiRouteKeeperAddr))
	h.Eq(int64(0), delta.Allowance(lo.Address(), multiRouteProtocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(deltaPath))
	multiRouteAssertNoSpenderAllowances()
	h.Eq(ownerAlphaBeforeOrder-multiRouteAmount, alpha.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerBetaBefore, beta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerGammaBefore, gamma.BalanceOf(multiRouteOwnerAddr))
	multiRouteAssertEqualIntSlices(routerCustodyBefore, multiRouteBalances(allTokens, []address{multiRouteRouterAddr}))
	h.Eq(orderIntermediateBefore[0], beta.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateBefore[1], gamma.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateBefore[2], delta.BalanceOf(lo.Address()))
	h.Eq(int64(6002), partialSnapshot.FilledInput())
	h.Eq(int64(3999), partialSnapshot.RemainingInput())
	h.Eq(cumulativeOutputAfterTwo, partialSnapshot.GrossOutput())
	h.Eq(cumulativeFeeAfterTwo, partialSnapshot.ExecutionFee())
	h.Ok(lo.GetOrder(orderID) == nil, "completed order must be absent")
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(false, orders.Has(plimit.OrderKey(orderID)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(multiRouteOwnerAddr, orderID)))
	h.Detail("Limit execution fees forwarded to ProtocolFee", h.Amount(delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore, deltaPath))
	h.Detail("intermediate custody", ufmt.Sprintf("MRBETA %d, MRGAMMA %d",
		beta.BalanceOf(lo.Address()), gamma.BalanceOf(lo.Address())))

	println()
}

func checkMultiRoutePostconditions() {
	h.Eq(int64(0), alpha.Allowance(multiRouteOwnerAddr, lo.Address()))

	multiRouteAssertNoSpenderAllowances()
}
func multiRouteAssertNoSpenderAllowances() {
	for _, token := range allTokens {
		h.Eq(int64(0), token.Allowance(lo.Address(), multiRouteRouterAddr))
		h.Eq(int64(0), token.Allowance(lo.Address(), multiRouteProtocolFeeAddr))
	}
}

func multiRouteAddPool(
	cur realm,
	path0, path1 string,
	ledger0, ledger1 *grc20.PrivateLedger,
) {
	if path1 < path0 {
		path0, path1 = path1, path0
		ledger0, ledger1 = ledger1, ledger0
	}

	testing.SetRealm(multiRouteAdminRealm)
	gns.Approve(cross(cur), multiRoutePoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), path0, path1, multiRouteFeeTier,
		gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)

	testing.SetRealm(multiRouteLPRealm)
	multiRouteApprove(cross(cur), ledger0, multiRoutePoolAddr, multiRouteMaxApprove)
	multiRouteApprove(cross(cur), ledger1, multiRoutePoolAddr, multiRouteMaxApprove)
	position.Mint(
		cross(cur), path0, path1, multiRouteFeeTier, -10000, 10000,
		"1000000", "1000000", "0", "0", time.Now().Unix()+3600, multiRouteLPAddr, "",
	)
}

func multiRouteMustMint(ledger *grc20.PrivateLedger, owner address, amount int64) {
	if err := ledger.Mint(owner, amount); err != nil {
		panic(err.Error())
	}
}

func multiRouteApprove(
	cur realm,
	ledger *grc20.PrivateLedger,
	spender address,
	amount int64,
) {
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err.Error())
	}
}

func multiRouteExpectedOutput(
	inputPath, outputPath string,
	amountIn int64,
	routeArr, quoteArr string,
) int64 {
	amountInString, amountOutString, err := router.DrySwapRoute(
		inputPath, outputPath, multiRouteIntString(amountIn), "EXACT_IN", routeArr, quoteArr, "1",
	)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(multiRouteIntString(amountIn), amountInString)

	amountOut, err := strconv.ParseInt(amountOutString, 10, 64)
	if err != nil {
		panic(err.Error())
	}

	h.Ok(amountOut > 0, "Router quote must produce positive output")

	return amountOut
}

func multiRouteBalances(tokens []*grc20.Token, accounts []address) []int64 {
	balances := make([]int64, 0, len(tokens)*len(accounts))
	for _, account := range accounts {
		for _, token := range tokens {
			balances = append(balances, token.BalanceOf(account))
		}
	}

	return balances
}

func multiRouteAssertEqualIntSlices(want, got []int64) {
	h.Eq(len(want), len(got))

	for i := range want {
		h.Eq(want[i], got[i])
	}
}

func multiRouteFeeAccrued(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func multiRouteIntString(value int64) string {
	return ufmt.Sprintf("%d", value)
}

// Output:
// [SCENARIO] 1. Create a registered factory-token order with multi-hop routes available
// [INFO] CreateOrder by owner
//     input   : MRALPHA -> MRDELTA, deposit 10001 MRALPHA, minimum output 1 MRDELTA
//     debited : 10001 MRALPHA from owner
//     order   : #1 by owner, MRALPHA -> MRDELTA, OPEN
//     terms   : 10001 MRALPHA for 1 MRDELTA, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 MRALPHA, refunded 0 MRALPHA, remaining 10001 MRALPHA
//     output  : gross 0 MRDELTA, execution fee 0 MRDELTA, owner net 0 MRDELTA
//     indexes : 1 global, 1 owner entries
//     escrow  : 10001 MRALPHA, 0 MRDELTA
//     pending : 0 MRALPHA / 0 MRDELTA execution fees
//     direct route: pool available at creation: false
//
// [SCENARIO] 2. Keeper selects the two-hop route for the first partial fill
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 3001 MRALPHA, routes gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRBETA:500*POOL*gno.land/r/demo/main.MRBETA:gno.land/r/demo/main.MRDELTA:500, quotes 100
//     fill    : sold 3001 MRALPHA, gross 2989 MRDELTA, execution fee 14 MRDELTA
//     owner   : paid 2975 MRDELTA to owner, input refund 0 MRALPHA
//     total   : filled 3001 MRALPHA, gross 2989 MRDELTA, execution fee 14 MRDELTA, remaining 7000 MRALPHA
//     order   : #1 by owner, MRALPHA -> MRDELTA, PARTIALLY_FILLED
//     terms   : 10001 MRALPHA for 1 MRDELTA, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 3001 MRALPHA, refunded 0 MRALPHA, remaining 7000 MRALPHA
//     output  : gross 2989 MRDELTA, execution fee 14 MRDELTA, owner net 2975 MRDELTA
//     indexes : 1 global, 1 owner entries
//     escrow  : 7000 MRALPHA, 0 MRDELTA
//     pending : 0 MRALPHA / 0 MRDELTA execution fees
//     intermediate custody: MRBETA 0, MRGAMMA 0
//
// [SCENARIO] 3. Keeper switches to the three-hop route for the second partial fill
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 3001 MRALPHA, routes gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRBETA:500*POOL*gno.land/r/demo/main.MRBETA:gno.land/r/demo/main.MRGAMMA:500*POOL*gno.land/r/demo/main.MRGAMMA:gno.land/r/demo/main.MRDELTA:500, quotes 100
//     fill    : sold 3001 MRALPHA, gross 2976 MRDELTA, execution fee 15 MRDELTA
//     owner   : paid 2961 MRDELTA to owner, input refund 0 MRALPHA
//     total   : filled 6002 MRALPHA, gross 5965 MRDELTA, execution fee 29 MRDELTA, remaining 3999 MRALPHA
//     order   : #1 by owner, MRALPHA -> MRDELTA, PARTIALLY_FILLED
//     terms   : 10001 MRALPHA for 1 MRDELTA, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 6002 MRALPHA, refunded 0 MRALPHA, remaining 3999 MRALPHA
//     output  : gross 5965 MRDELTA, execution fee 29 MRDELTA, owner net 5936 MRDELTA
//     indexes : 1 global, 1 owner entries
//     escrow  : 3999 MRALPHA, 0 MRDELTA
//     pending : 0 MRALPHA / 0 MRDELTA execution fees
//     rounding carry: 1
//     cumulative fee: 29 MRDELTA
//
// [SCENARIO] 4. Add the direct pool and split the final input across routes
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 3999 MRALPHA, routes gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRDELTA:500,gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRGAMMA:500*POOL*gno.land/r/demo/main.MRGAMMA:gno.land/r/demo/main.MRDELTA:500, quotes 70,30
//     fill    : sold 3999 MRALPHA, gross 3986 MRDELTA, execution fee 20 MRDELTA
//     owner   : paid 3966 MRDELTA to owner, input refund 0 MRALPHA
//     total   : filled 10001 MRALPHA, gross 9951 MRDELTA, execution fee 49 MRDELTA, remaining 0 MRALPHA
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 MRALPHA, 0 MRDELTA
//     pending : 0 MRALPHA / 0 MRDELTA execution fees
//     Limit execution fees forwarded to ProtocolFee: 49 MRDELTA
//     intermediate custody: MRBETA 0, MRGAMMA 0
//
// [SCENARIO] done
