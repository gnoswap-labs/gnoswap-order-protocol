// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	position "gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr       = testutils.TestAddress("slippage-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("slippage-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	devopsAddr      = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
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
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] Forward slippage minimum accounts for the Limit execution fee")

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
	h.Eq(uint64(1), slippageOrderID)
	h.Eq(aliceFooBefore-10000, foo.BalanceOf(aliceAddr))

	order := lo.GetOrder(slippageOrderID)
	h.Eq(int64(10000), order.MakingAmount())
	h.Eq(int64(9500), order.TakingAmount())
	h.Eq(int64(100), order.SlippageBps())
	h.Eq(fooPath, order.TokenIn())
	h.Eq(barPath, order.TokenOut())
	slippageOrderSnapshot := *order
	h.Eq(plimit.OrderStatusOpen, slippageOrderSnapshot.Status(time.Now().Unix()))
	testing.SetRealm(keeperRealm)

	actualInput, routerNetOutput := lo.ExecuteOrder(cross(cur), slippageOrderID, 10000, forwardRouteArr, "100")
	h.Eq(int64(10000), actualInput)

	fee := h.FeeFor(routerNetOutput, slippageOrderSnapshot.ExecutionFeeRate())
	h.Ok(routerNetOutput-fee >= 9405, "owner must receive the 9,405 slippage-adjusted minimum after execution fee")
	h.Eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore >= fee, "protocol_fee must receive the Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(barPath)-protocolFeeAccountingBarBefore >= fee, "protocol_fee must account for the Limit execution fee")
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(aliceFooBefore-10000, foo.BalanceOf(aliceAddr))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	println("[EXPECTED] forward owner-net output", bar.BalanceOf(aliceAddr)-aliceBarBefore, "minimum", int64(9405), "fee", fee, "router output", routerNetOutput)

	h.Eq(int64(15), slippageOrderSnapshot.ExecutionFeeRate())
	h.Eq(int64(10000), slippageOrderSnapshot.RemainingInput())
	h.Eq(int64(0), slippageOrderSnapshot.FilledInput())
	h.Eq(true, lo.GetOrder(slippageOrderID) == nil)
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(false, orders.Has(plimit.OrderKey(slippageOrderID)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, slippageOrderID)))
}

func feeAccruedByProtocolFee(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

// Output:
// [SCENARIO] Forward slippage minimum accounts for the Limit execution fee
// [EXPECTED] forward owner-net output 9957 minimum 9405 fee 14 router output 9971
