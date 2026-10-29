// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"strconv"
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
	fee500                     uint32 = 500
	maxApprove                 int64  = 9223372036854775806
	forwardMakingAmount        int64  = 20001
	forwardTakingAmount        int64  = 20139
	forwardFillAmount          int64  = 10000
	forwardSlippageBps         int64  = 100
	forwardExecutionFeeRate    int64  = 15
	forwardMinimumOwnerNet     int64  = 9969
	forwardMinimumRouterOutput int64  = 9983
)

var (
	adminAddr, _             = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm               = testing.NewUserRealm(adminAddr)
	poolAddr, _              = access.GetAddress(prbac.ROLE_POOL.String())
	routerAddr, _            = access.GetAddress(prbac.ROLE_ROUTER.String())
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
	forwardQuoteOutput       int64
	forwardFillOutput        int64
	forwardFee               int64
	slippageOrderSnapshot    plimit.Order
)

func main(cur realm) {
	setupSlippageForward(cur)
	createForwardSlippageOrder(cur)
	executeForwardSlippageOrder(cur)
	cancelForwardSlippageRemainder(cur)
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
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), forwardExecutionFeeRate)
	h.Eq(uint64(0), router.GetSwapFee())
}

func createForwardSlippageOrder(cur realm) {
	println("[SCENARIO] 1. Create a forward partial order with a slippage-adjusted owner minimum")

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
		forwardMakingAmount, forwardTakingAmount, forwardSlippageBps, time.Now().Unix()+86400,
	)
	h.Eq(uint64(1), slippageOrderID)
	h.Eq(aliceFooBefore-forwardMakingAmount, foo.BalanceOf(aliceAddr))

	order := lo.GetOrder(slippageOrderID)
	h.Eq(forwardMakingAmount, order.MakingAmount())
	h.Eq(forwardTakingAmount, order.TakingAmount())
	h.Eq(forwardSlippageBps, order.SlippageBps())
	h.Eq(fooPath, order.TokenIn())
	h.Eq(barPath, order.TokenOut())
	slippageOrderSnapshot = *order
	h.Eq(plimit.OrderStatusOpen, slippageOrderSnapshot.Status(time.Now().Unix()))

	denominator := forwardMakingAmount * 10000
	minimumNumerator := forwardTakingAmount * forwardFillAmount * (10000 - forwardSlippageBps)
	minimumOwnerNet := (minimumNumerator + denominator - 1) / denominator
	h.Eq(forwardMinimumOwnerNet, minimumOwnerNet)
	minimumRouterOutput := (minimumOwnerNet-1)*10000/(10000-forwardExecutionFeeRate) + 1
	h.Eq(forwardMinimumRouterOutput, minimumRouterOutput)

	actualRouterMinimum, err := order.GetMinimumOutput(forwardFillAmount)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(minimumRouterOutput, actualRouterMinimum)

	quotedInput, quotedOutput, err := router.DrySwapRoute(
		fooPath, barPath, strconv.FormatInt(forwardFillAmount, 10),
		"EXACT_IN", forwardRoute, "100", "1",
	)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(strconv.FormatInt(forwardFillAmount, 10), quotedInput)

	forwardQuoteOutput, err = strconv.ParseInt(quotedOutput, 10, 64)
	if err != nil {
		panic(err.Error())
	}

	h.Ok(
		forwardQuoteOutput >= minimumRouterOutput && forwardQuoteOutput <= minimumRouterOutput+2,
		"Router quote must be within two raw BAR units above the fee-adjusted minimum",
	)
	h.Detail("minimum owner net", h.Amount(minimumOwnerNet, barPath))
	h.Detail("minimum Router output", h.Amount(minimumRouterOutput, barPath))
	h.Detail("pre-fill Router quote", h.Amount(forwardQuoteOutput, barPath))
	h.PrintConfig()

	println()
}

func executeForwardSlippageOrder(cur realm) {
	testing.SetRealm(keeperRealm)
	println("[SCENARIO] 2. Execute a partial fill near the fee-adjusted minimum")

	before := lo.GetOrder(slippageOrderID)
	h.Eq(plimit.OrderStatusOpen, before.Status(time.Now().Unix()))
	actualInput, routerOutput := h.Execute(
		0, cur, slippageOrderID, forwardFillAmount, forwardRoute, "100",
	)
	h.Eq(forwardFillAmount, actualInput)
	h.Eq(forwardQuoteOutput, routerOutput)
	h.Ok(
		routerOutput >= forwardMinimumRouterOutput && routerOutput <= forwardMinimumRouterOutput+2,
		"actual Router output must be within two raw BAR units above the fee-adjusted minimum",
	)

	fee := h.FeeFor(
		before.GrossOutput()+routerOutput,
		slippageOrderSnapshot.ExecutionFeeRate(),
	) - before.ExecutionFee()
	h.Ok(fee > 0, "partial fill must charge a positive Limit execution fee")
	ownerNet := routerOutput - fee
	h.Ok(ownerNet >= forwardMinimumOwnerNet, "owner must receive the ceil-rounded 9,969 minimum net output")

	forwardFillOutput = routerOutput
	forwardFee = fee

	h.Eq(aliceBarBefore+ownerNet, bar.BalanceOf(aliceAddr))
	h.Eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(protocolBarBefore+fee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(protocolAccountingBefore+fee, feeAccruedByProtocolFee(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(fooEscrowBefore+forwardMakingAmount-forwardFillAmount, foo.BalanceOf(lo.Address()))
	h.Eq(aliceFooBefore-forwardMakingAmount, foo.BalanceOf(aliceAddr))

	partialOrder := lo.GetOrder(slippageOrderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partialOrder.Status(time.Now().Unix()))
	h.Eq(forwardFillAmount, partialOrder.FilledInput())
	h.Eq(forwardMakingAmount-forwardFillAmount, partialOrder.RemainingInput())
	h.Eq(routerOutput, partialOrder.GrossOutput())
	h.Eq(fee, partialOrder.ExecutionFee())
	h.Detail("actual owner net", h.Amount(ownerNet, barPath))
	h.Detail("Limit execution fee", h.Amount(fee, barPath))

	println()
}

func cancelForwardSlippageRemainder(cur realm) {
	println("[SCENARIO] 3. Cancel the remainder after verifying the partial fill")
	testing.SetRealm(aliceRealm)

	partialOrder := lo.GetOrder(slippageOrderID)
	h.Eq(forwardMakingAmount-forwardFillAmount, partialOrder.RemainingInput())
	refund := h.Cancel(0, cur, slippageOrderID)
	h.Eq(forwardMakingAmount-forwardFillAmount, refund)
	h.Eq(aliceFooBefore-forwardFillAmount, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+forwardFillOutput-forwardFee, bar.BalanceOf(aliceAddr))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(protocolBarBefore+forwardFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(protocolAccountingBefore+forwardFee, feeAccruedByProtocolFee(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
}

func checkForwardSlippageCompletion() {
	h.Eq(forwardExecutionFeeRate, slippageOrderSnapshot.ExecutionFeeRate())
	h.Eq(forwardMakingAmount, slippageOrderSnapshot.RemainingInput())
	h.Eq(int64(0), slippageOrderSnapshot.FilledInput())
	h.Eq(int64(0), slippageOrderSnapshot.GrossOutput())
	h.Eq(int64(0), slippageOrderSnapshot.ExecutionFee())
	h.Eq(plimit.OrderStatusOpen, slippageOrderSnapshot.Status(time.Now().Unix()))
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
// [SCENARIO] 1. Create a forward partial order with a slippage-adjusted owner minimum
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 20001 FOO, minimum output 20139 BAR
//     debited : 20001 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 20001 FOO for 20139 BAR, slippage 100 bps, execution fee 15 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 20001 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 20001 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     minimum owner net: 9969 BAR
//     minimum Router output: 9983 BAR
//     pre-fill Router quote: 9985 BAR
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 2. Execute a partial fill near the fee-adjusted minimum
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 10000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 10000 FOO, gross 9985 BAR, execution fee 14 BAR
//     owner   : paid 9971 BAR to owner, input refund 0 FOO
//     total   : filled 10000 FOO, gross 9985 BAR, execution fee 14 BAR, remaining 10001 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 20001 FOO for 20139 BAR, slippage 100 bps, execution fee 15 bps, expires at 1234654290
//     settled : filled 10000 FOO, refunded 0 FOO, remaining 10001 FOO
//     output  : gross 9985 BAR, execution fee 14 BAR, owner net 9971 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10001 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     actual owner net: 9971 BAR
//     Limit execution fee: 14 BAR
//
// [SCENARIO] 3. Cancel the remainder after verifying the partial fill
// [INFO] CancelOrder #1 by owner
//     refund  : 10001 FOO
//     settled : previously filled 10000 FOO, gross 9985 BAR, execution fee 14 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [SCENARIO] done
