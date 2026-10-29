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
	"gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _             = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm               = testing.NewUserRealm(adminAddr)
	poolAddr, _              = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr                = testutils.TestAddress("slippage-alice")
	aliceRealm               = testing.NewUserRealm(aliceAddr)
	keeperAddr               = testutils.TestAddress("slippage-keeper")
	keeperRealm              = testing.NewUserRealm(keeperAddr)
	devopsAddr               = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr          = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath                  = "gno.land/r/onbloc/foo.FOO"
	barPath                  = "gno.land/r/onbloc/bar.BAR"
	forwardRoute             string
	slippageOrderID          uint64
	aliceFooBefore           int64
	aliceBarBefore           int64
	devopsBarBefore          int64
	protocolBarBefore        int64
	protocolAccountingBefore int64
	barEscrowBefore          int64
	keeperBarBefore          int64
	fooEscrowBefore          int64
	slippageOrderSnapshot    plimit.Order
)

func main(cur realm) {
	setupSlippageForward(cur)
	createForwardSlippageOrder(cur)
	executeForwardSlippageOrder(cur)
	checkForwardSlippageCompletion()
	println("[SCENARIO] done")
}

func setupSlippageForward(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "owner")
	h.RegisterName(keeperAddr, "keeper")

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
}

func createForwardSlippageOrder(cur realm) {
	println("[SCENARIO] 1. Create a forward order with a slippage-adjusted owner minimum")

	forwardRoute = fooPath + ":" + barPath + ":500"

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bar.Approve(cross(cur), lo.Address(), maxApprove)

	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	devopsBarBefore = bar.BalanceOf(devopsAddr)
	protocolBarBefore = bar.BalanceOf(protocolFeeAddr)
	protocolAccountingBefore = feeAccruedByProtocolFee(barPath)
	barEscrowBefore = bar.BalanceOf(lo.Address())
	keeperBarBefore = bar.BalanceOf(keeperAddr)
	fooEscrowBefore = foo.BalanceOf(lo.Address())
	slippageOrderID = h.Create(
		0, cur, fooPath, barPath,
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
	slippageOrderSnapshot = *order
	h.Eq(plimit.OrderStatusOpen, slippageOrderSnapshot.Status(time.Now().Unix()))
	h.Detail("minimum owner net", h.Amount(
		slippageOrderSnapshot.TakingAmount()*(10000-slippageOrderSnapshot.SlippageBps())/10000,
		barPath,
	))
	h.PrintConfig()

	println()
}

func executeForwardSlippageOrder(cur realm) {
	testing.SetRealm(keeperRealm)
	println("[SCENARIO] 2. Execute the full input and verify net output after the fee")

	actualInput, routerOutput := h.Execute(0, cur, slippageOrderID, 10000, forwardRoute, "100")
	h.Eq(int64(10000), actualInput)

	fee := h.FeeFor(routerOutput, slippageOrderSnapshot.ExecutionFeeRate())
	minimumOwnerNet := slippageOrderSnapshot.TakingAmount() * (10000 - slippageOrderSnapshot.SlippageBps()) / 10000

	h.Ok(routerOutput-fee >= 9405, "owner must receive the 9,405 slippage-adjusted minimum after execution fee")
	h.Eq(aliceBarBefore+routerOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr)-protocolBarBefore >= fee, "protocol_fee must receive the Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(barPath)-protocolAccountingBefore >= fee, "protocol_fee must account for the Limit execution fee")
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(aliceFooBefore-10000, foo.BalanceOf(aliceAddr))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Detail("required net output", h.Amount(minimumOwnerNet, barPath))

	println()
}

func checkForwardSlippageCompletion() {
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
// [SCENARIO] 1. Create a forward order with a slippage-adjusted owner minimum
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9500 BAR
//     debited : 10000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9500 BAR, slippage 100 bps, execution fee 15 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     minimum owner net: 9405 BAR
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 2. Execute the full input and verify net output after the fee
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 10000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 10000 FOO, gross 9971 BAR, execution fee 14 BAR
//     owner   : paid 9957 BAR to owner, input refund 0 FOO
//     total   : filled 10000 FOO, gross 9971 BAR, execution fee 14 BAR, remaining 0 FOO
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     required net output: 9405 BAR
//
// [SCENARIO] done
