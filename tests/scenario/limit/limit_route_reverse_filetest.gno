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
	reverseRouteFeeTier    uint32 = 100
	reverseRouteMaxApprove int64  = 9223372036854775806
	reverseRouteAmount     int64  = 1000
	reverseRouteFeeBps     int64  = 50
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
	println("[SCENARIO] Limit order executes an independently selected reverse-direction route")
	testing.SetRealm(reverseRouteAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, reverseRouteKeeperAddr)
	reverseRouteSetupPool(cur)
	testing.SetRealm(reverseRouteAdminRealm)
	foo.Transfer(cross(cur), reverseRouteOwnerAddr, 30_000)
	bar.Transfer(cross(cur), reverseRouteOwnerAddr, 30_000)

	reverseRouteArr := reverseRouteFooPath + ":" + reverseRouteBarPath + ":100"
	canonicalPoolPath := pool.GetPoolPath(reverseRouteFooPath, reverseRouteBarPath, reverseRouteFeeTier)
	reverseRouteOK(reverseRouteArr != canonicalPoolPath, "reverse route must not use the canonical sorted pool path")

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
	eq(uint64(1), orderID)
	eq(ownerFooBeforeOrder-reverseRouteAmount, foo.BalanceOf(reverseRouteOwnerAddr))
	eq(ownerBarBeforeOrder, bar.BalanceOf(reverseRouteOwnerAddr))
	eq(fooEscrowBefore+reverseRouteAmount, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(reverseRouteOwnerAddr, lo.Address()))
	eq(reverseRouteFooPath, lo.GetOrder(orderID).TokenIn())
	eq(reverseRouteBarPath, lo.GetOrder(orderID).TokenOut())
	orderSnapshot := *lo.GetOrder(orderID)
	eq(plimit.OrderStatusOpen, orderSnapshot.Status(time.Now().Unix()))

	testing.SetRealm(reverseRouteKeeperRealm)

	routerOutput := reverseRouteDryOutput(reverseRouteFooPath, reverseRouteBarPath, reverseRouteAmount, reverseRouteArr)
	ownerOutputBefore := bar.BalanceOf(reverseRouteOwnerAddr)
	devopsOutputBefore := bar.BalanceOf(reverseRouteDevopsAddr)
	keeperOutputBefore := bar.BalanceOf(reverseRouteKeeperAddr)
	protocolFeeOutputBefore := bar.BalanceOf(reverseRouteFeeAddr)
	protocolFeeAccountingBefore := reverseRouteFeeAccrued(reverseRouteBarPath)
	actualInput, actualOutput := lo.ExecuteOrder(cross(cur), orderID, reverseRouteAmount, reverseRouteArr, "100")
	eq(reverseRouteAmount, actualInput)
	eq(routerOutput, actualOutput)
	fee := reverseRouteFeeFor(routerOutput, reverseRouteFeeBps)
	eq(ownerOutputBefore+routerOutput-fee, bar.BalanceOf(reverseRouteOwnerAddr))
	eq(ownerFooBeforeOrder-reverseRouteAmount, foo.BalanceOf(reverseRouteOwnerAddr))
	eq(devopsOutputBefore, bar.BalanceOf(reverseRouteDevopsAddr))
	eq(keeperOutputBefore, bar.BalanceOf(reverseRouteKeeperAddr))
	reverseRouteOK(bar.BalanceOf(reverseRouteFeeAddr)-protocolFeeOutputBefore >= fee,
		"protocol_fee must receive the reverse Limit execution fee")
	reverseRouteOK(reverseRouteFeeAccrued(reverseRouteBarPath)-protocolFeeAccountingBefore >= fee,
		"protocol_fee must account for the reverse Limit execution fee")
	eq(int64(0), bar.Allowance(lo.Address(), reverseRouteFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(reverseRouteBarPath))
	eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), reverseRouteRouterAddr))
	eq(int64(0), bar.Allowance(lo.Address(), reverseRouteRouterAddr))
	eq(int64(0), foo.Allowance(reverseRouteOwnerAddr, lo.Address()))
	eq(true, lo.GetOrder(orderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(reverseRouteOwnerAddr, orderID)))
	eq(int64(0), orderSnapshot.FilledInput())
	eq(reverseRouteAmount, orderSnapshot.RemainingInput())
	println("[RESULT] reverse route input", actualInput, "gross output", actualOutput, "execution fee", fee, "owner net", bar.BalanceOf(reverseRouteOwnerAddr)-ownerOutputBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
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

	eq(reverseRouteIntString(amount), amountIn)

	return reverseRouteParseInt(amountOut)
}

func reverseRouteFeeFor(output, executionFeeBps int64) int64 {
	return output * executionFeeBps / 10000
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

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func reverseRouteOK(condition bool, message string) {
	if !condition {
		panic("assertion failed: " + message)
	}
}

// Output:
// [SCENARIO] Limit order executes an independently selected reverse-direction route
// [RESULT] reverse route input 1000 gross output 997 execution fee 4 owner net 993 live indexes 0 0
