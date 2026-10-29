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
	"gno.land/r/gnoswap/router"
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
	slippageReverseFeeTier       uint32 = 500
	slippageReverseApprove       int64  = 9223372036854775806
	slippageReverseExecutionRate int64  = 15
)

var (
	slippageReverseAdminAddr    = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	slippageReverseAdminRealm   = testing.NewUserRealm(slippageReverseAdminAddr)
	slippageReversePoolAddr     = access.MustGetAddress(prbac.ROLE_POOL.String())
	slippageReverseRouterAddr   = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	slippageReverseOwnerAddr    = testutils.TestAddress("slippage-alice")
	slippageReverseOwnerRealm   = testing.NewUserRealm(slippageReverseOwnerAddr)
	slippageReverseKeeperAddr   = testutils.TestAddress("slippage-keeper")
	slippageReverseKeeperRealm  = testing.NewUserRealm(slippageReverseKeeperAddr)
	slippageReverseDevopsAddr   = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	slippageReverseFeeAddr      = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	slippageReverseFooPath      = "gno.land/r/onbloc/foo.FOO"
	slippageReverseBarPath      = "gno.land/r/onbloc/bar.BAR"
	reverseRouteArr             string
	reverseOrderID              uint64
	ownerFooBefore              int64
	ownerBarBefore              int64
	devopsFooBefore             int64
	keeperFooBefore             int64
	barEscrowBefore             int64
	protocolFeeFooBefore        int64
	protocolFeeAccountingBefore int64
	fooEscrowBefore             int64
	reverseOrderSnapshot        plimit.Order
)

func main(cur realm) {
	setupSlippageReverse(cur)
	createReverseSlippageOrder(cur)
	executeReverseSlippageOrder(cur)
	checkReverseSlippageCompletion()
	println("[SCENARIO] done")
}

func setupSlippageReverse(cur realm) {
	h.RegisterName(slippageReverseAdminAddr, "admin")
	h.RegisterName(slippageReverseOwnerAddr, "owner")
	h.RegisterName(slippageReverseKeeperAddr, "keeper")

	testing.SetRealm(slippageReverseAdminRealm)
	h.CreatePool(0, cur, slippageReverseFeeTier)
	h.Fund(0, cur, slippageReverseFooPath, slippageReverseOwnerAddr, 5_000_000_000)
	h.Fund(0, cur, slippageReverseBarPath, slippageReverseOwnerAddr, 5_000_000_000)
	testing.SetRealm(slippageReverseOwnerRealm)
	foo.Approve(cross(cur), slippageReversePoolAddr, slippageReverseApprove)
	bar.Approve(cross(cur), slippageReversePoolAddr, slippageReverseApprove)
	position.Mint(
		cross(cur), slippageReverseBarPath, slippageReverseFooPath, slippageReverseFeeTier,
		-50000, 50000, "10000000", "10000000", "0", "0",
		time.Now().Unix()+3600, slippageReverseOwnerAddr, "",
	)
	testing.SetRealm(slippageReverseAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, slippageReverseKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), slippageReverseExecutionRate)
	h.Eq(uint64(0), router.GetSwapFee())
}

func createReverseSlippageOrder(cur realm) {
	println("[SCENARIO] 1. Create a reverse-direction order with a slippage-adjusted owner minimum")

	testing.SetRealm(slippageReverseOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), slippageReverseApprove)
	bar.Approve(cross(cur), lo.Address(), slippageReverseApprove)

	ownerFooBefore = foo.BalanceOf(slippageReverseOwnerAddr)
	ownerBarBefore = bar.BalanceOf(slippageReverseOwnerAddr)
	devopsFooBefore = foo.BalanceOf(slippageReverseDevopsAddr)
	keeperFooBefore = foo.BalanceOf(slippageReverseKeeperAddr)
	barEscrowBefore = bar.BalanceOf(lo.Address())
	protocolFeeFooBefore = foo.BalanceOf(slippageReverseFeeAddr)
	protocolFeeAccountingBefore = slippageReverseFeeAccrued(slippageReverseFooPath)
	fooEscrowBefore = foo.BalanceOf(lo.Address())
	reverseOrderID = h.Create(
		0, cur, slippageReverseBarPath, slippageReverseFooPath,
		1000, 900, 100, time.Now().Unix()+86400,
	)
	reverseOrderSnapshot = *lo.GetOrder(reverseOrderID)
	h.Eq(plimit.OrderStatusOpen, reverseOrderSnapshot.Status(time.Now().Unix()))
	h.Eq(uint64(1), reverseOrderID)
	h.Eq(ownerBarBefore-1000, bar.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(ownerFooBefore, foo.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(barEscrowBefore+1000, bar.BalanceOf(lo.Address()))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Detail("minimum owner net", h.Amount(
		reverseOrderSnapshot.TakingAmount()*(10000-reverseOrderSnapshot.SlippageBps())/10000,
		slippageReverseFooPath,
	))
	h.PrintConfig()

	reverseRouteArr = slippageReverseBarPath + ":" + slippageReverseFooPath + ":500"

	println()
}

func executeReverseSlippageOrder(cur realm) {
	println("[SCENARIO] 2. Execute the full reverse-direction input and verify net output after the Limit fee")
	testing.SetRealm(slippageReverseKeeperRealm)

	before := lo.GetOrder(reverseOrderID)
	reverseInput, reverseRouterOutput := h.Execute(
		0, cur, reverseOrderID, 1000, reverseRouteArr, "100",
	)
	h.Eq(int64(1000), reverseInput)

	reverseFee := h.FeeFor(
		before.GrossOutput()+reverseRouterOutput,
		reverseOrderSnapshot.ExecutionFeeRate(),
	) - before.ExecutionFee()
	h.Ok(reverseFee > 0, "reverse-direction fill must charge a positive Limit execution fee")
	reverseOwnerNet := reverseRouterOutput - reverseFee
	minimumOwnerNet := reverseOrderSnapshot.TakingAmount() * (10000 - reverseOrderSnapshot.SlippageBps()) / 10000

	h.Eq(int64(891), minimumOwnerNet)
	h.Ok(reverseOwnerNet >= minimumOwnerNet, "reverse-direction owner output must meet the 891 slippage-adjusted minimum")
	h.Eq(ownerFooBefore+reverseOwnerNet, foo.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(ownerBarBefore-1000, bar.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(devopsFooBefore, foo.BalanceOf(slippageReverseDevopsAddr))
	h.Eq(keeperFooBefore, foo.BalanceOf(slippageReverseKeeperAddr))
	h.Eq(protocolFeeFooBefore+reverseFee, foo.BalanceOf(slippageReverseFeeAddr))
	h.Eq(protocolFeeAccountingBefore+reverseFee, slippageReverseFeeAccrued(slippageReverseFooPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), slippageReverseRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), slippageReverseRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), slippageReverseFeeAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), slippageReverseFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(slippageReverseFooPath))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Detail("minimum owner net", h.Amount(minimumOwnerNet, slippageReverseFooPath))
	h.Detail("Limit execution fee forwarded", h.Amount(reverseFee, slippageReverseFooPath))

	println()
}

func checkReverseSlippageCompletion() {
	h.Eq(slippageReverseExecutionRate, reverseOrderSnapshot.ExecutionFeeRate())
	h.Eq(int64(1000), reverseOrderSnapshot.RemainingInput())
	h.Eq(int64(0), reverseOrderSnapshot.FilledInput())
	h.Eq(true, lo.GetOrder(reverseOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(reverseOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(slippageReverseOwnerAddr, reverseOrderID)))
}

func slippageReverseFeeAccrued(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

// Output:
// [SCENARIO] 1. Create a reverse-direction order with a slippage-adjusted owner minimum
// [INFO] CreateOrder by owner
//     input   : BAR -> FOO, deposit 1000 BAR, minimum output 900 FOO
//     debited : 1000 BAR from owner
//     order   : #1 by owner, BAR -> FOO, OPEN
//     terms   : 1000 BAR for 900 FOO, slippage 100 bps, execution fee 15 bps, expires at 1234654290
//     settled : filled 0 BAR, refunded 0 BAR, remaining 1000 BAR
//     output  : gross 0 FOO, execution fee 0 FOO, owner net 0 FOO
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 BAR, 0 FOO
//     pending : 0 BAR / 0 FOO execution fees
//     minimum owner net: 891 FOO
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 2. Execute the full reverse-direction input and verify net output after the Limit fee
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 1000 BAR, routes gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500, quotes 100
//     fill    : sold 1000 BAR, gross 998 FOO, execution fee 1 FOO
//     owner   : paid 997 FOO to owner, input refund 0 BAR
//     total   : filled 1000 BAR, gross 998 FOO, execution fee 1 FOO, remaining 0 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 BAR, 0 FOO
//     pending : 0 BAR / 0 FOO execution fees
//     minimum owner net: 891 FOO
//     Limit execution fee forwarded: 1 FOO
//
// [SCENARIO] done
