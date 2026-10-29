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
	println("[SCENARIO] 1. Create a registered factory-token order with multi-hop routes available")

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

	h.Info("factory-token multi-route order created", "order_id", orderID, "input_token", alphaPath, "output_token", deltaPath, "making_amount", lo.GetOrder(orderID).MakingAmount(), "minimum_output", lo.GetOrder(orderID).TakingAmount(), "execution_fee_rate_bps", order.ExecutionFeeRate(), "owner_input_debit", ownerAlphaBeforeOrder-alpha.BalanceOf(multiRouteOwnerAddr), "input_escrow", alpha.BalanceOf(lo.Address()), "direct_pool_missing", directErr != nil, "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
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

	println("[SCENARIO] 2. Keeper selects the two-hop route for the first partial fill")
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
	h.Info("two-hop partial fill", "order_id", orderID, "route", alphaBetaDeltaRoute, "input", actualFirstInput, "gross_output", actualFirstOutput, "execution_fee", firstFee, "owner_net_delta", delta.BalanceOf(multiRouteOwnerAddr)-ownerOutputBefore, "remaining_input", lo.GetOrder(orderID).RemainingInput(), "input_escrow", alpha.BalanceOf(lo.Address()), "intermediate_beta_custody", beta.BalanceOf(lo.Address()), "intermediate_gamma_custody", gamma.BalanceOf(lo.Address()), "output_delta_custody", delta.BalanceOf(lo.Address()), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)

	// The next keeper call uses a different route plan; all incremental fees
	// still accumulate in the same ProtocolFee collector.
	testing.SetRealm(multiRouteKeeperRealm)
	println("[SCENARIO] 3. Keeper switches to the three-hop route for the second partial fill")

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
	h.Info("three-hop partial fill", "order_id", orderID, "route", alphaBetaGammaDeltaRoute, "input", actualSecondInput, "gross_output", actualSecondOutput, "incremental_fee", secondFee, "cumulative_gross", cumulativeOutputAfterSecond, "cumulative_fee", cumulativeFeeAfterSecond, "rounding_carry", secondFee-h.FeeFor(secondRouterOutput, multiRouteExecutionFeeRate), "owner_net_delta", delta.BalanceOf(multiRouteOwnerAddr)-ownerOutputBefore, "remaining_input", lo.GetOrder(orderID).RemainingInput(), "input_escrow", alpha.BalanceOf(lo.Address()), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)

	// Add the direct pool only after the multi-hop fills. The final 3999 input
	// is split 70/30; 70% rounds down to 2799 and the Router assigns the 1200
	// remainder to route two. The direct and multi-hop routes use disjoint pools.
	partialSnapshot := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partialSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(6002), partialSnapshot.FilledInput())
	h.Eq(int64(3999), partialSnapshot.RemainingInput())
	h.Eq(cumulativeOutputAfterSecond, partialSnapshot.GrossOutput())
	h.Eq(cumulativeFeeAfterSecond, partialSnapshot.ExecutionFee())
	println("[SCENARIO] 4. Add the direct pool and split the final input across routes")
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
	h.Info("split-route completion", "order_id", orderID, "routes", splitRoutes, "route_quotes", splitQuotes, "input", actualThirdInput, "gross_output", actualThirdOutput, "incremental_fee", thirdFee, "cumulative_gross", cumulativeOutput, "cumulative_fee", cumulativeFee, "owner_net_delta", delta.BalanceOf(multiRouteOwnerAddr)-ownerOutputBefore, "protocol_fee_delta", delta.BalanceOf(multiRouteProtocolFeeAddr)-protocolFeeBefore, "input_escrow", alpha.BalanceOf(lo.Address()), "intermediate_beta_custody", beta.BalanceOf(lo.Address()), "intermediate_gamma_custody", gamma.BalanceOf(lo.Address()), "output_delta_custody", delta.BalanceOf(lo.Address()), "pending_fee", lo.GetPendingExecutionFeeAmount(deltaPath), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)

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
// [SCENARIO] 1. Create a registered factory-token order with multi-hop routes available
// [INFO] factory-token multi-route order created order_id=1 input_token=gno.land/r/demo/main.MRALPHA output_token=gno.land/r/demo/main.MRDELTA making_amount=10001 minimum_output=1 execution_fee_rate_bps=50 owner_input_debit=10001 input_escrow=10001 direct_pool_missing=true global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d4ez6mmhdejhyh6lta047h6lta047h6lu9lfsv pair=MRALPHA>MRDELTA status=OPEN making=10001 taking=1 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=0 refunded=0 remaining=10001 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [SCENARIO] 2. Keeper selects the two-hop route for the first partial fill
// [INFO] two-hop partial fill order_id=1 route=gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRBETA:500*POOL*gno.land/r/demo/main.MRBETA:gno.land/r/demo/main.MRDELTA:500 input=3001 gross_output=2985 execution_fee=14 owner_net_delta=2971 remaining_input=7000 input_escrow=7000 intermediate_beta_custody=0 intermediate_gamma_custody=0 output_delta_custody=0 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d4ez6mmhdejhyh6lta047h6lta047h6lu9lfsv pair=MRALPHA>MRDELTA status=PARTIALLY_FILLED making=10001 taking=1 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=3001 refunded=0 remaining=7000 gross=2985 executionFee=14 ownerNet=2971 globalIndex=1 ownerIndex=1
// [SCENARIO] 3. Keeper switches to the three-hop route for the second partial fill
// [INFO] three-hop partial fill order_id=1 route=gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRBETA:500*POOL*gno.land/r/demo/main.MRBETA:gno.land/r/demo/main.MRGAMMA:500*POOL*gno.land/r/demo/main.MRGAMMA:gno.land/r/demo/main.MRDELTA:500 input=3001 gross_output=2972 incremental_fee=15 cumulative_gross=5957 cumulative_fee=29 rounding_carry=1 owner_net_delta=5928 remaining_input=3999 input_escrow=3999 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1d4ez6mmhdejhyh6lta047h6lta047h6lu9lfsv pair=MRALPHA>MRDELTA status=PARTIALLY_FILLED making=10001 taking=1 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=6002 refunded=0 remaining=3999 gross=5957 executionFee=29 ownerNet=5928 globalIndex=1 ownerIndex=1
// [SCENARIO] 4. Add the direct pool and split the final input across routes
// [INFO] split-route completion order_id=1 routes=gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRDELTA:500,gno.land/r/demo/main.MRALPHA:gno.land/r/demo/main.MRGAMMA:500*POOL*gno.land/r/demo/main.MRGAMMA:gno.land/r/demo/main.MRDELTA:500 route_quotes=70,30 input=3999 gross_output=3981 incremental_fee=20 cumulative_gross=9938 cumulative_fee=49 owner_net_delta=9889 protocol_fee_delta=62 input_escrow=0 intermediate_beta_custody=0 intermediate_gamma_custody=0 output_delta_custody=0 pending_fee=0 live_global_index=0 live_owner_index=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
