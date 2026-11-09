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
	reverseRouteArr         string
	reverseOrderID          uint64
	ownerFooBeforeOrder     int64
	ownerBarBeforeOrder     int64
	fooEscrowBefore         int64
	barEscrowBefore         int64
	orderSnapshot           plimit.Order
)

func main(cur realm) {
	setupReverseRoute(cur)
	createReverseRouteOrder(cur)
	executeReverseRouteOrder(cur)
	checkReverseRouteCompletion()
	println("[SCENARIO] done")
}

func setupReverseRoute(cur realm) {
	h.RegisterName(reverseRouteAdminAddr, "admin")
	h.RegisterName(reverseRouteOwnerAddr, "owner")
	h.RegisterName(reverseRouteKeeperAddr, "keeper")

	testing.SetRealm(reverseRouteAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, reverseRouteKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	h.Eq(uint64(0), router.GetSwapFee())
	reverseRouteSetupPool(cur)
	testing.SetRealm(reverseRouteAdminRealm)
	foo.Transfer(cross(cur), reverseRouteOwnerAddr, 30_000)
	bar.Transfer(cross(cur), reverseRouteOwnerAddr, 30_000)
}

func createReverseRouteOrder(cur realm) {
	println("[SCENARIO] 1. Create a FOO-to-BAR order against an independently selected reverse-direction pool")

	reverseRouteArr = reverseRouteFooPath + ":" + reverseRouteBarPath + ":100"
	canonicalPoolPath := pool.GetPoolPath(reverseRouteFooPath, reverseRouteBarPath, reverseRouteFeeTier)
	h.Ok(reverseRouteArr != canonicalPoolPath, "reverse route must not use the canonical sorted pool path")

	testing.SetRealm(reverseRouteOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), reverseRouteAmount)
	ownerFooBeforeOrder = foo.BalanceOf(reverseRouteOwnerAddr)
	ownerBarBeforeOrder = bar.BalanceOf(reverseRouteOwnerAddr)
	fooEscrowBefore = foo.BalanceOf(lo.Address())
	barEscrowBefore = bar.BalanceOf(lo.Address())
	reverseOrderID = h.Create(
		0, cur, reverseRouteFooPath, reverseRouteBarPath,
		reverseRouteAmount, 1, 0, time.Now().Unix()+3600,
	)
	h.Eq(uint64(1), reverseOrderID)
	h.Eq(ownerFooBeforeOrder-reverseRouteAmount, foo.BalanceOf(reverseRouteOwnerAddr))
	h.Eq(ownerBarBeforeOrder, bar.BalanceOf(reverseRouteOwnerAddr))
	h.Eq(fooEscrowBefore+reverseRouteAmount, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(reverseRouteOwnerAddr, lo.Address()))
	h.Eq(reverseRouteFooPath, lo.GetOrder(reverseOrderID).TokenIn())
	h.Eq(reverseRouteBarPath, lo.GetOrder(reverseOrderID).TokenOut())
	orderSnapshot = *lo.GetOrder(reverseOrderID)
	h.Eq(plimit.OrderStatusOpen, orderSnapshot.Status(time.Now().Unix()))
	h.Detail("execution route", reverseRouteArr)
	h.Detail("pool path", canonicalPoolPath)

	println()
}

func executeReverseRouteOrder(cur realm) {
	testing.SetRealm(reverseRouteKeeperRealm)
	println("[SCENARIO] 2. Keeper executes the order using the reverse-direction route")

	routerOutput := reverseRouteDryOutput(reverseRouteFooPath, reverseRouteBarPath, reverseRouteAmount, reverseRouteArr)
	ownerOutputBefore := bar.BalanceOf(reverseRouteOwnerAddr)
	devopsOutputBefore := bar.BalanceOf(reverseRouteDevopsAddr)
	keeperOutputBefore := bar.BalanceOf(reverseRouteKeeperAddr)
	protocolFeeOutputBefore := bar.BalanceOf(reverseRouteFeeAddr)
	protocolFeeAccountingBefore := reverseRouteFeeAccrued(reverseRouteBarPath)
	actualInput, actualOutput := h.Execute(0, cur, reverseOrderID, reverseRouteAmount, reverseRouteArr, "0")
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

	println()
}

func checkReverseRouteCompletion() {
	h.Eq(true, lo.GetOrder(reverseOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(reverseOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(reverseRouteOwnerAddr, reverseOrderID)))
	h.Eq(int64(0), orderSnapshot.FilledInput())
	h.Eq(reverseRouteAmount, orderSnapshot.RemainingInput())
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
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 1 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 1 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     execution route: gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:100
//     pool path: gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:100
//
// [SCENARIO] 2. Keeper executes the order using the reverse-direction route
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 1000 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:100, sqrt price limit 0
//     fill    : sold 1000 FOO, pool output 998 BAR, execution fee 1 BAR
//     owner   : paid 997 BAR to owner, input refund 0 FOO
//     total   : filled 1000 FOO, pool output 998 BAR, execution fee 1 BAR, remaining 0 FOO
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
