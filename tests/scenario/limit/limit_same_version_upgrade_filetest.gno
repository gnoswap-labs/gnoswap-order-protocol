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
	"gno.land/r/gnoswap/router"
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
	aliceAddr       = testutils.TestAddress("upgrade-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("upgrade-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	routerAddr      = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

var (
	orderID              uint64
	aliceFooBefore       int64
	aliceBarBefore       int64
	protocolFeeBarBefore int64
	keeperBarBefore      int64
	inputEscrowBefore    int64
	outputEscrowBefore   int64
	routeArr             string
	aliceFooAllowance    int64
	firstOutput          int64
	firstFee             int64
	partialSnapshot      plimit.Order
)

func main(cur realm) {
	setupSameVersionUpgrade(cur)
	scenarioPartialFillBeforeUpgrade(cur)
	scenarioUpgradePreservesState(cur)
	scenarioCompleteUpgradedOrder(cur)
	println("[SCENARIO] done")
}

func setupSameVersionUpgrade(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "Alice")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(protocolFeeAddr, "ProtocolFee")
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)
	router.SetSwapFee(cross(cur), 0)
	h.PrintConfig()
}

func scenarioPartialFillBeforeUpgrade(cur realm) {
	println("[SCENARIO] 1. Alice's partial fill establishes the state before a same-version implementation upgrade")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore = bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore = bar.BalanceOf(keeperAddr)
	inputEscrowBefore = foo.BalanceOf(lo.Address())
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	orderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)

	aliceFooAllowance = foo.Allowance(aliceAddr, lo.Address())
	h.Eq(maxApprove-1000, aliceFooAllowance)

	testing.SetRealm(keeperRealm)

	routeArr = fooPath + ":" + barPath + ":500"
	orderBeforeFill := *lo.GetOrder(orderID)
	firstInput, output := h.Execute(0, cur, orderID, 400, routeArr, "100")
	firstOutput = output
	firstFee = h.FeeFor(orderBeforeFill.GrossOutput()+firstOutput, orderBeforeFill.ExecutionFeeRate()) - orderBeforeFill.ExecutionFee()

	h.Eq(int64(400), firstInput)
	h.Ok(firstFee > 0, "partial fill must charge its snapshotted execution fee")
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeBarBefore+firstFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(aliceFooAllowance, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	oldPartial := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, oldPartial.Status(time.Now().Unix()))
	h.Eq(int64(400), oldPartial.FilledInput())
	h.Eq(int64(600), oldPartial.RemainingInput())
	h.Eq(firstOutput, oldPartial.GrossOutput())
	h.Eq(int64(50), oldPartial.ExecutionFeeRate())
	h.Eq(firstFee, oldPartial.ExecutionFee())
	h.Info("The partial fill forwarded its fee before the implementation upgrade")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore)
	println()
}

func scenarioUpgradePreservesState(cur realm) {
	println("[SCENARIO] 2. Same-version upgrade retains the live order and its cumulative settlement fields")
	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeRate(cross(cur), 100)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	h.Eq(int64(100), lo.GetConfig().ExecutionFeeRate())
	h.PrintConfig()

	upgradedOrder := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, upgradedOrder.Status(time.Now().Unix()))
	h.Eq(int64(400), upgradedOrder.FilledInput())
	h.Eq(int64(600), upgradedOrder.RemainingInput())
	h.Eq(int64(50), upgradedOrder.ExecutionFeeRate())
	h.Eq(firstOutput, upgradedOrder.GrossOutput())
	h.Eq(firstFee, upgradedOrder.ExecutionFee())
	partialSnapshot = *upgradedOrder
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(orderID, orders.Get(plimit.OrderKey(orderID)).(*plimit.Order).ID())
	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	h.Info("The same-version upgrade retains the live order and fee snapshot")
	h.PrintOrder(orderID)
	h.PrintEscrow()
	println()
}

func scenarioCompleteUpgradedOrder(cur realm) {
	println("[SCENARIO] 3. The upgraded order completes using its original cumulative fee snapshot")
	testing.SetRealm(keeperRealm)

	beforeCompletion := *lo.GetOrder(orderID)
	protocolFeeBeforeCompletion := bar.BalanceOf(protocolFeeAddr)
	currentConfigRate := lo.GetConfig().ExecutionFeeRate()
	secondInput, secondOutput := h.Execute(0, cur, orderID, 600, routeArr, "100")
	totalGross := beforeCompletion.GrossOutput() + secondOutput
	totalFee := h.FeeFor(totalGross, beforeCompletion.ExecutionFeeRate())
	incrementalFee := totalFee - beforeCompletion.ExecutionFee()
	h.Ok(incrementalFee > 0, "post-upgrade fill must charge its cumulative fee delta")
	individuallyRoundedFees := firstFee + h.FeeFor(secondOutput, beforeCompletion.ExecutionFeeRate())

	h.Eq(int64(600), secondInput)
	h.Eq(int64(50), beforeCompletion.ExecutionFeeRate())
	h.Ok(totalFee != individuallyRoundedFees, "cumulative fee must differ from individually rounded fill fees")
	h.Ok(totalFee != h.FeeFor(totalGross, currentConfigRate), "order fee must use its 50-bps snapshot, not the 100-bps current config")
	h.Eq(int64(100), currentConfigRate)
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalGross-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeBeforeCompletion+incrementalFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(protocolFeeBarBefore+totalFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(currentConfigRate, lo.GetConfig().ExecutionFeeRate())

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(aliceFooAllowance, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(int64(400), partialSnapshot.FilledInput())
	h.Eq(int64(600), partialSnapshot.RemainingInput())
	h.Eq(int64(50), partialSnapshot.ExecutionFeeRate())
	h.Eq(firstOutput, partialSnapshot.GrossOutput())
	h.Eq(firstFee, partialSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("The completed order retained its original cumulative fee calculation")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore)
	h.Detail("cumulative snapshot fee", totalFee)
	h.Detail("individually rounded fees", individuallyRoundedFees)
	h.Detail("current-config fee (not charged)", h.FeeFor(totalGross, currentConfigRate))
	println()
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. Alice's partial fill establishes the state before a same-version implementation upgrade
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 400 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 400 FOO, gross 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to Alice, input refund 0 FOO
//     total   : filled 400 FOO, gross 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #1 by Alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] The partial fill forwarded its fee before the implementation upgrade
//     ProtocolFee BAR delta: 1
//
// [SCENARIO] 2. Same-version upgrade retains the live order and its cumulative settlement fields
// [INFO] Limit configuration
//     fees    : execution fee 100 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
// [INFO] The same-version upgrade retains the live order and fee snapshot
//     order   : #1 by Alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. The upgraded order completes using its original cumulative fee snapshot
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 600 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 600 FOO, gross 598 BAR, execution fee 3 BAR
//     owner   : paid 595 BAR to Alice, input refund 0 FOO
//     total   : filled 1000 FOO, gross 996 BAR, execution fee 4 BAR, remaining 0 FOO
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] The completed order retained its original cumulative fee calculation
//     ProtocolFee BAR delta: 4
//     cumulative snapshot fee: 4
//     individually rounded fees: 3
//     current-config fee (not charged): 9
//
// [SCENARIO] done
