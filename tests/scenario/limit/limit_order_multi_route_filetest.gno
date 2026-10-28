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
)

func main(cur realm) {
	println("[SCENARIO] Cumulative multi-route fills across two-hop, three-hop, and split Router routes")

	alpha, alphaLedger := grc20.NewToken("Limit Multi-route Alpha", "MRALPHA", 6, 0, cur)
	alphaPath := grc20reg.Register(cross(cur), alpha, "")
	beta, betaLedger := grc20.NewToken("Limit Multi-route Beta", "MRBETA", 6, 1, cur)
	betaPath := grc20reg.Register(cross(cur), beta, "")
	gamma, gammaLedger := grc20.NewToken("Limit Multi-route Gamma", "MRGAMMA", 6, 2, cur)
	gammaPath := grc20reg.Register(cross(cur), gamma, "")
	delta, deltaLedger := grc20.NewToken("Limit Multi-route Delta", "MRDELTA", 6, 3, cur)
	deltaPath := grc20reg.Register(cross(cur), delta, "")

	for _, ledger := range []*grc20.PrivateLedger{alphaLedger, betaLedger, gammaLedger, deltaLedger} {
		multiRouteMustMint(ledger, multiRouteOwnerAddr, 50_000)
		multiRouteMustMint(ledger, multiRouteLPAddr, 50_000_000)
	}

	// Seed two-hop, three-hop, and split routes. No Alpha/Delta pool exists yet.
	multiRouteAddPool(cur, alphaPath, betaPath, alphaLedger, betaLedger)
	multiRouteAddPool(cur, betaPath, deltaPath, betaLedger, deltaLedger)
	multiRouteAddPool(cur, betaPath, gammaPath, betaLedger, gammaLedger)
	multiRouteAddPool(cur, gammaPath, deltaPath, gammaLedger, deltaLedger)
	multiRouteAddPool(cur, alphaPath, gammaPath, alphaLedger, gammaLedger)

	alphaBetaDeltaRoute := alphaPath + ":" + betaPath + ":500*POOL*" + betaPath + ":" + deltaPath + ":500"
	alphaBetaGammaDeltaRoute := alphaPath + ":" + betaPath + ":500*POOL*" + betaPath + ":" + gammaPath + ":500*POOL*" + gammaPath + ":" + deltaPath + ":500"
	alphaDeltaDirectRoute := alphaPath + ":" + deltaPath + ":500"
	alphaGammaDeltaRoute := alphaPath + ":" + gammaPath + ":500*POOL*" + gammaPath + ":" + deltaPath + ":500"

	// Router confirms the direct input/output pool is absent, while the
	// order can still be created against its registered tokens.
	testing.SetRealm(multiRouteAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, multiRouteKeeperAddr)
	lo.SetExecutionFeeRate(cross(cur), multiRouteExecutionFeeRate)

	_, _, directErr := router.DrySwapRoute(
		alphaPath, deltaPath, "1000", "EXACT_IN", alphaDeltaDirectRoute, "100", "1",
	)
	h.Ok(directErr != nil && strings.Contains(directErr.Error(), "pool does not exist"), "fixture must have no direct Alpha/Delta pool before order creation")

	testing.SetRealm(multiRouteOwnerRealm)
	multiRouteApprove(cross(cur), alphaLedger, lo.Address(), multiRouteAmount)

	ownerAlphaBeforeOrder := alpha.BalanceOf(multiRouteOwnerAddr)
	ownerDeltaBeforeOrder := delta.BalanceOf(multiRouteOwnerAddr)
	orderID := lo.CreateOrder(
		cross(cur), alphaPath, deltaPath, multiRouteAmount, 1, 0, time.Now().Unix()+86400,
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

	println("[INFO] order created:", orderID, "input escrow:", alpha.BalanceOf(lo.Address()), "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
	// First fill is an explicit two-hop route even though no direct Alpha/Delta
	// pool exists. Router dry output is the backend-style quote; execution must
	// consume the complete input and deliver that output.
	allTokens := []*grc20.Token{alpha, beta, gamma, delta}
	ownerBetaBefore := beta.BalanceOf(multiRouteOwnerAddr)
	ownerGammaBefore := gamma.BalanceOf(multiRouteOwnerAddr)
	routerCustodyBefore := multiRouteBalances(allTokens, []address{multiRouteRouterAddr})
	orderIntermediateCustodyBefore := multiRouteBalances(
		[]*grc20.Token{beta, gamma, delta}, []address{lo.Address()},
	)
	ownerOutputBefore := delta.BalanceOf(multiRouteOwnerAddr)
	protocolFeeBefore := delta.BalanceOf(multiRouteProtocolFeeAddr)
	protocolFeeAccountingBefore := multiRouteFeeAccrued(deltaPath)
	devopsBefore := delta.BalanceOf(multiRouteDevopsAddr)
	keeperBefore := delta.BalanceOf(multiRouteKeeperAddr)

	testing.SetRealm(multiRouteKeeperRealm)

	firstInput := int64(3001)
	firstRouterOutput := multiRouteExpectedOutput(
		alphaPath, deltaPath, firstInput, alphaBetaDeltaRoute, "100",
	)
	actualFirstInput, actualFirstOutput := lo.ExecuteOrder(
		cross(cur), orderID, firstInput, alphaBetaDeltaRoute, "100",
	)
	h.Eq(firstInput, actualFirstInput)
	h.Eq(firstRouterOutput, actualFirstOutput)
	firstFee := h.FeeFor(firstRouterOutput, multiRouteExecutionFeeRate)
	h.Ok(firstFee > 0, "first multi-hop fill must charge an execution fee")
	h.Eq(ownerOutputBefore+firstRouterOutput-firstFee, delta.BalanceOf(multiRouteOwnerAddr))
	h.Ok(delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore >= firstFee, "protocol_fee must receive the Limit execution fee")
	h.Ok(multiRouteFeeAccrued(deltaPath)-protocolFeeAccountingBefore >= firstFee, "protocol_fee must account for the Limit execution fee")
	h.Eq(devopsBefore, delta.BalanceOf(multiRouteDevopsAddr))
	h.Eq(keeperBefore, delta.BalanceOf(multiRouteKeeperAddr))
	h.Eq(int64(0), delta.Allowance(lo.Address(), multiRouteProtocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(deltaPath))
	h.Eq(int64(7000), alpha.BalanceOf(lo.Address()))
	h.Eq(int64(0), alpha.Allowance(lo.Address(), multiRouteRouterAddr))
	h.Eq(ownerBetaBefore, beta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerGammaBefore, gamma.BalanceOf(multiRouteOwnerAddr))
	multiRouteAssertEqualIntSlices(routerCustodyBefore, multiRouteBalances(allTokens, []address{multiRouteRouterAddr}))
	h.Eq(orderIntermediateCustodyBefore[0], beta.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateCustodyBefore[1], gamma.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateCustodyBefore[2], delta.BalanceOf(lo.Address()))
	println("[INFO] two-hop fill: input", actualFirstInput, "gross output", actualFirstOutput, "fee", firstFee, "owner net delta", delta.BalanceOf(multiRouteOwnerAddr)-ownerOutputBefore, "remaining", lo.GetOrder(orderID).RemainingInput())

	// The next keeper call uses a different route plan; all incremental fees
	// still accumulate in the same ProtocolFee collector.
	testing.SetRealm(multiRouteKeeperRealm)

	secondInput := int64(3001)
	secondRouterOutput := multiRouteExpectedOutput(
		alphaPath, deltaPath, secondInput, alphaBetaGammaDeltaRoute, "100",
	)
	actualSecondInput, actualSecondOutput := lo.ExecuteOrder(
		cross(cur), orderID, secondInput, alphaBetaGammaDeltaRoute, "100",
	)
	h.Eq(secondInput, actualSecondInput)
	h.Eq(secondRouterOutput, actualSecondOutput)
	cumulativeOutputAfterSecond := firstRouterOutput + secondRouterOutput
	cumulativeFeeAfterSecond := h.FeeFor(cumulativeOutputAfterSecond, multiRouteExecutionFeeRate)
	secondFee := cumulativeFeeAfterSecond - firstFee
	h.Ok(secondFee > 0, "second multi-hop fill must charge its cumulative fee delta")
	h.Ok(secondFee != h.FeeFor(secondRouterOutput, multiRouteExecutionFeeRate), "second incremental fee must include the cumulative rounding carry")
	h.Eq(ownerOutputBefore+cumulativeOutputAfterSecond-cumulativeFeeAfterSecond, delta.BalanceOf(multiRouteOwnerAddr))
	h.Ok(delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore >= cumulativeFeeAfterSecond, "protocol_fee must receive the cumulative Limit execution fees")
	h.Ok(multiRouteFeeAccrued(deltaPath)-protocolFeeAccountingBefore >= cumulativeFeeAfterSecond, "protocol_fee must account for the cumulative Limit execution fees")
	h.Eq(devopsBefore, delta.BalanceOf(multiRouteDevopsAddr))
	h.Eq(keeperBefore, delta.BalanceOf(multiRouteKeeperAddr))
	h.Eq(int64(0), delta.Allowance(lo.Address(), multiRouteProtocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(deltaPath))
	h.Eq(int64(3999), alpha.BalanceOf(lo.Address()))
	h.Eq(ownerBetaBefore, beta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerGammaBefore, gamma.BalanceOf(multiRouteOwnerAddr))
	println("[INFO] three-hop fill: input", actualSecondInput, "gross output", actualSecondOutput, "incremental fee", secondFee, "cumulative gross", cumulativeOutputAfterSecond, "cumulative fee", cumulativeFeeAfterSecond, "rounding carry:", secondFee-h.FeeFor(secondRouterOutput, multiRouteExecutionFeeRate))

	// Add the direct pool only after the multi-hop fills. The final 3999 input
	// is split 70/30; 70% rounds down to 2799 and the Router assigns the 1200
	// remainder to route two. The direct and multi-hop routes use disjoint pools.
	partialSnapshot := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partialSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(6002), partialSnapshot.FilledInput())
	h.Eq(int64(3999), partialSnapshot.RemainingInput())
	h.Eq(cumulativeOutputAfterSecond, partialSnapshot.GrossOutput())
	h.Eq(cumulativeFeeAfterSecond, partialSnapshot.ExecutionFee())
	multiRouteAddPool(cur, alphaPath, deltaPath, alphaLedger, deltaLedger)
	testing.SetRealm(multiRouteKeeperRealm)

	thirdInput := int64(3999)
	splitRoutes := alphaDeltaDirectRoute + "," + alphaGammaDeltaRoute
	splitQuotes := "70,30"
	thirdRouterOutput := multiRouteExpectedOutput(
		alphaPath, deltaPath, thirdInput, splitRoutes, splitQuotes,
	)
	actualThirdInput, actualThirdOutput := lo.ExecuteOrder(
		cross(cur), orderID, thirdInput, splitRoutes, splitQuotes,
	)
	h.Eq(thirdInput, actualThirdInput)
	h.Eq(thirdRouterOutput, actualThirdOutput)
	h.Eq(int64(0), alpha.BalanceOf(lo.Address()))
	h.Eq(int64(0), alpha.Allowance(lo.Address(), multiRouteRouterAddr))
	h.Eq(int64(0), delta.Allowance(lo.Address(), multiRouteRouterAddr))

	cumulativeOutput := cumulativeOutputAfterSecond + thirdRouterOutput
	cumulativeFee := h.FeeFor(cumulativeOutput, multiRouteExecutionFeeRate)
	thirdFee := cumulativeFee - cumulativeFeeAfterSecond
	h.Ok(thirdFee > 0, "split fill must charge its cumulative fee delta")
	h.Eq(ownerOutputBefore+cumulativeOutput-cumulativeFee, delta.BalanceOf(multiRouteOwnerAddr))
	h.Ok(delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore >= cumulativeFee, "protocol_fee must receive the total Limit execution fees")
	h.Ok(multiRouteFeeAccrued(deltaPath)-protocolFeeAccountingBefore >= cumulativeFee, "protocol_fee must account for the total Limit execution fees")
	h.Eq(devopsBefore, delta.BalanceOf(multiRouteDevopsAddr))
	h.Eq(keeperBefore, delta.BalanceOf(multiRouteKeeperAddr))
	h.Eq(int64(0), delta.Allowance(lo.Address(), multiRouteProtocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(deltaPath))
	h.Eq(ownerAlphaBeforeOrder-multiRouteAmount, alpha.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerBetaBefore, beta.BalanceOf(multiRouteOwnerAddr))
	h.Eq(ownerGammaBefore, gamma.BalanceOf(multiRouteOwnerAddr))
	multiRouteAssertEqualIntSlices(routerCustodyBefore, multiRouteBalances(allTokens, []address{multiRouteRouterAddr}))
	h.Eq(orderIntermediateCustodyBefore[0], beta.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateCustodyBefore[1], gamma.BalanceOf(lo.Address()))
	h.Eq(orderIntermediateCustodyBefore[2], delta.BalanceOf(lo.Address()))
	h.Eq(int64(6002), partialSnapshot.FilledInput())
	h.Eq(int64(3999), partialSnapshot.RemainingInput())
	h.Eq(cumulativeOutputAfterSecond, partialSnapshot.GrossOutput())
	h.Eq(cumulativeFeeAfterSecond, partialSnapshot.ExecutionFee())
	h.Ok(lo.GetOrder(orderID) == nil, "completed order must be absent")
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(false, orders.Has(plimit.OrderKey(orderID)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(multiRouteOwnerAddr, orderID)))
	println("[RESULT] split-route completion: cumulative gross", cumulativeOutput, "cumulative fee", cumulativeFee, "owner net delta", delta.BalanceOf(multiRouteOwnerAddr)-ownerOutputBefore, "protocol-fee delta", delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
	println("[EXPECTED] split route consumed final input; completed order indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner net", delta.BalanceOf(multiRouteOwnerAddr)-ownerOutputBefore, "cumulative execution fee", cumulativeFee)

	h.Eq(int64(0), alpha.Allowance(multiRouteOwnerAddr, lo.Address()))

	for _, token := range allTokens {
		h.Eq(int64(0), token.Allowance(lo.Address(), multiRouteRouterAddr))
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
// [SCENARIO] Cumulative multi-route fills across two-hop, three-hop, and split Router routes
// [INFO] order created: 1 input escrow: 10001 live indexes: 1 1
// [INFO] two-hop fill: input 3001 gross output 2985 fee 14 owner net delta 2971 remaining 7000
// [INFO] three-hop fill: input 3001 gross output 2972 incremental fee 15 cumulative gross 5957 cumulative fee 29 rounding carry: 1
// [RESULT] split-route completion: cumulative gross 9938 cumulative fee 49 owner net delta 9889 protocol-fee delta 62 live indexes 0 0
// [EXPECTED] split route consumed final input; completed order indexes: 0 0 owner net 9889 cumulative execution fee 49
