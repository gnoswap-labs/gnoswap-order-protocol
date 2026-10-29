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
	reverseRouteFeeTier    uint32 = 100
	reverseRouteMaxApprove int64  = 9223372036854775806
	reverseRouteAmount     int64  = 1000
)

var (
	reverseRouteAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	reverseRouteAdminRealm  = testing.NewUserRealm(reverseRouteAdminAddr)
	reverseRoutePoolAddr    = access.MustGetAddress(prbac.ROLE_POOL.String())
	reverseRouteRouterAddr  = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	reverseRouteLPAddr      = testutils.TestAddress("rrev-lp")
	reverseRouteLPRealm     = testing.NewUserRealm(reverseRouteLPAddr)
	reverseRouteOwnerAddr   = testutils.TestAddress("rrev-owner")
	reverseRouteOwnerRealm  = testing.NewUserRealm(reverseRouteOwnerAddr)
	reverseRouteKeeperAddr  = testutils.TestAddress("rrev-keeper")
	reverseRouteKeeperRealm = testing.NewUserRealm(reverseRouteKeeperAddr)
	reverseRouteDevopsAddr  = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	reverseRouteFeeAddr     = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	reverseRouteFooPath     = "gno.land/r/onbloc/foo.FOO"
	reverseRouteBarPath     = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	println("[SCENARIO] 1. Create a FOO-to-BAR order against an independently selected reverse-direction pool")
	testing.SetRealm(reverseRouteAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, reverseRouteKeeperAddr)
	reverseRouteSetupPool(cur)
	testing.SetRealm(reverseRouteAdminRealm)
	foo.Transfer(cross(cur), reverseRouteOwnerAddr, 30_000)
	bar.Transfer(cross(cur), reverseRouteOwnerAddr, 30_000)

	reverseRouteArr := reverseRouteFooPath + ":" + reverseRouteBarPath + ":100"
	canonicalPoolPath := pool.GetPoolPath(reverseRouteFooPath, reverseRouteBarPath, reverseRouteFeeTier)
	h.Ok(reverseRouteArr != canonicalPoolPath, "reverse route must not use the canonical sorted pool path")

	testing.SetRealm(reverseRouteOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), reverseRouteAmount)
	ownerFooBeforeOrder := foo.BalanceOf(reverseRouteOwnerAddr)
	ownerBarBeforeOrder := bar.BalanceOf(reverseRouteOwnerAddr)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	barEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), reverseRouteFooPath, reverseRouteBarPath,
		reverseRouteAmount, 1, 0, time.Now().Unix()+3600,
	)
	h.Eq(uint64(1), orderID)
	h.Eq(ownerFooBeforeOrder-reverseRouteAmount, foo.BalanceOf(reverseRouteOwnerAddr))
	h.Eq(ownerBarBeforeOrder, bar.BalanceOf(reverseRouteOwnerAddr))
	h.Eq(fooEscrowBefore+reverseRouteAmount, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(reverseRouteOwnerAddr, lo.Address()))
	h.Eq(reverseRouteFooPath, lo.GetOrder(orderID).TokenIn())
	h.Eq(reverseRouteBarPath, lo.GetOrder(orderID).TokenOut())
	orderSnapshot := *lo.GetOrder(orderID)
	h.Info("reverse-route order created", "order_id", orderID, "input_token", reverseRouteFooPath, "output_token", reverseRouteBarPath, "route", reverseRouteArr, "making_amount", lo.GetOrder(orderID).MakingAmount(), "minimum_output", lo.GetOrder(orderID).TakingAmount(), "owner_input_debit", ownerFooBeforeOrder-foo.BalanceOf(reverseRouteOwnerAddr), "input_escrow", foo.BalanceOf(lo.Address()), "remaining_input", lo.GetOrder(orderID).RemainingInput(), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
	h.Eq(plimit.OrderStatusOpen, orderSnapshot.Status(time.Now().Unix()))

	testing.SetRealm(reverseRouteKeeperRealm)
	println("[SCENARIO] 2. Keeper executes the order using the reverse-direction route")

	routerOutput := reverseRouteDryOutput(reverseRouteFooPath, reverseRouteBarPath, reverseRouteAmount, reverseRouteArr)
	ownerOutputBefore := bar.BalanceOf(reverseRouteOwnerAddr)
	devopsOutputBefore := bar.BalanceOf(reverseRouteDevopsAddr)
	keeperOutputBefore := bar.BalanceOf(reverseRouteKeeperAddr)
	protocolFeeOutputBefore := bar.BalanceOf(reverseRouteFeeAddr)
	protocolFeeAccountingBefore := reverseRouteFeeAccrued(reverseRouteBarPath)
	actualInput, actualOutput := lo.ExecuteOrder(cross(cur), orderID, reverseRouteAmount, reverseRouteArr, "100")
	h.Eq(reverseRouteAmount, actualInput)
	h.Eq(routerOutput, actualOutput)
	fee := h.FeeFor(routerOutput, orderSnapshot.ExecutionFeeRate())
	h.Eq(ownerOutputBefore+routerOutput-fee, bar.BalanceOf(reverseRouteOwnerAddr))
	h.Eq(ownerFooBeforeOrder-reverseRouteAmount, foo.BalanceOf(reverseRouteOwnerAddr))
	h.Eq(devopsOutputBefore, bar.BalanceOf(reverseRouteDevopsAddr))
	h.Eq(keeperOutputBefore, bar.BalanceOf(reverseRouteKeeperAddr))
	h.Ok(bar.BalanceOf(reverseRouteFeeAddr)-protocolFeeOutputBefore >= fee, "protocol_fee must receive the reverse Limit execution fee")
	h.Ok(reverseRouteFeeAccrued(reverseRouteBarPath)-protocolFeeAccountingBefore >= fee, "protocol_fee must account for the reverse Limit execution fee")
	h.Eq(int64(0), bar.Allowance(lo.Address(), reverseRouteFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(reverseRouteBarPath))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), reverseRouteRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), reverseRouteRouterAddr))
	h.Eq(int64(0), foo.Allowance(reverseRouteOwnerAddr, lo.Address()))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(reverseRouteOwnerAddr, orderID)))
	h.Eq(int64(0), orderSnapshot.FilledInput())
	h.Eq(reverseRouteAmount, orderSnapshot.RemainingInput())
	h.Info("reverse-route full fill", "order_id", orderID, "route", reverseRouteArr, "input", actualInput, "gross_output", actualOutput, "execution_fee", fee, "owner_net", bar.BalanceOf(reverseRouteOwnerAddr)-ownerOutputBefore, "owner_input_debit", ownerFooBeforeOrder-foo.BalanceOf(reverseRouteOwnerAddr), "input_escrow", foo.BalanceOf(lo.Address())-fooEscrowBefore, "output_escrow", bar.BalanceOf(lo.Address())-barEscrowBefore, "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
}

func reverseRouteSetupPool(cur realm) {
	testing.SetRealm(reverseRouteAdminRealm)
	gns.Approve(cross(cur), reverseRoutePoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), reverseRouteBarPath, reverseRouteFooPath, reverseRouteFeeTier,
		gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)
	foo.Transfer(cross(cur), reverseRouteLPAddr, 50_000_000)
	bar.Transfer(cross(cur), reverseRouteLPAddr, 50_000_000)

	testing.SetRealm(reverseRouteLPRealm)
	foo.Approve(cross(cur), reverseRoutePoolAddr, reverseRouteMaxApprove)
	bar.Approve(cross(cur), reverseRoutePoolAddr, reverseRouteMaxApprove)
	position.Mint(
		cross(cur), reverseRouteBarPath, reverseRouteFooPath, reverseRouteFeeTier,
		-12000, 12000, "10000000", "10000000", "0", "0",
		time.Now().Unix()+3600, reverseRouteLPAddr, "",
	)
}

func reverseRouteDryOutput(input, output string, amount int64, route string) int64 {
	route = input + ":" + output + route[strings.LastIndex(route, ":"):]

	amountIn, amountOut, err := router.DrySwapRoute(
		input, output, reverseRouteIntString(amount), "EXACT_IN", route, "100", "1",
	)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(reverseRouteIntString(amount), amountIn)

	return reverseRouteParseInt(amountOut)
}

func reverseRouteFeeAccrued(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func reverseRouteParseInt(value string) int64 {
	parsed, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		panic(err.Error())
	}

	return parsed
}

func reverseRouteIntString(value int64) string {
	return ufmt.Sprintf("%d", value)
}

// Output:
// [SCENARIO] 1. Create a FOO-to-BAR order against an independently selected reverse-direction pool
// [INFO] reverse-route order created order_id=1 input_token=gno.land/r/onbloc/foo.FOO output_token=gno.land/r/onbloc/bar.BAR route=gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:100 making_amount=1000 minimum_output=1 owner_input_debit=1000 input_escrow=1000 remaining_input=1000 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1wfex2a3ddamkuetjta047h6lta047h6l827p4j pair=FOO>BAR status=OPEN making=1000 taking=1 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Keeper executes the order using the reverse-direction route
// [INFO] reverse-route full fill order_id=1 route=gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:100 input=1000 gross_output=997 execution_fee=1 owner_net=996 owner_input_debit=1000 input_escrow=0 output_escrow=0 live_global_index=0 live_owner_index=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
