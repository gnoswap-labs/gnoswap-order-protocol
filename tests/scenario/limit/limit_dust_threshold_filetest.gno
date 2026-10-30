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
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
	dustMaking int64  = 10000
	dustTaking int64  = 9000
	dustLimit  int64  = 100
)

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	aliceAddr       = testutils.TestAddress("dust-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("dust-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	routerAddr      = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
	routePath       = fooPath + ":" + barPath + ":500"
)

func main(cur realm) {
	setupDustThreshold(cur)
	verifyMinimumAmountBoundary(cur)
	runDefaultDustThresholdCases(cur)
	runCumulativeDustCase(cur)
	runDustConfigUpdateCase(cur)
	println("[SCENARIO] done")
}

func setupDustThreshold(cur realm) {
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "alice")
	h.RegisterName(keeperAddr, "keeper")
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	h.Eq(dustLimit, lo.GetConfig().DustThreshold())
	h.PrintConfig()
}

func verifyMinimumAmountBoundary(cur realm) {
	println("[SCENARIO] 1. The default minimum and raw-unit dust threshold govern accepted order sizes and residuals")
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	inputEscrowBeforeMinimum := foo.BalanceOf(lo.Address())
	aliceFooBeforeMinimum := foo.BalanceOf(aliceAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-004]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 99, 90, 0, time.Now().Unix()+3600)
	})
	minimumOrderID := h.Create(0, cur, fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Eq(int64(100), lo.GetOrder(minimumOrderID).MakingAmount())
	minimumMaking := lo.GetOrder(minimumOrderID).MakingAmount()
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	h.Eq(int64(100), h.Cancel(0, cur, minimumOrderID))
	h.Eq(aliceFooBeforeMinimum, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBeforeMinimum, foo.BalanceOf(lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("minimum amount boundary")
	h.Detail("configured minimum raw amount", lo.GetConfig().MinMakingAmount())
	h.Detail("accepted order amount", minimumMaking)
	h.Detail("rejected below-minimum amount", int64(99))
	println()
}

func runDefaultDustThresholdCases(cur realm) {
	println("[SCENARIO] 2. Default dust handling refunds residuals through 100 and keeps larger residuals live")
	runDefaultDustCase(cur, 1, false)
	runDefaultDustCase(cur, 99, false)
	runDefaultDustCase(cur, 100, true)
	runDefaultDustCase(cur, 101, false)
	runDefaultDustCase(cur, 0, false)
	println()
}

func runDefaultDustCase(cur realm, residual int64, withdrawalHalt bool) {
	testing.SetRealm(aliceRealm)

	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := h.Create(0, cur, fooPath, barPath, dustMaking, dustTaking, 0, time.Now().Unix()+3600)
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()

	fillAmount := dustMaking - residual
	if residual == 0 {
		fillAmount = dustMaking
	}

	if withdrawalHalt {
		testing.SetRealm(adminRealm)
		halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
		h.Eq(true, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))
	}

	testing.SetRealm(keeperRealm)

	actualInput, grossOutput := h.Execute(0, cur, orderID, fillAmount, routePath, "100")
	fee := h.FeeFor(grossOutput, feeRate)
	h.Eq(fillAmount, actualInput)
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBefore+fee, "ProtocolFee must receive the Limit execution fee")
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	refundIn := foo.BalanceOf(aliceAddr) - (aliceFooBefore - dustMaking)
	remainingInput := foo.BalanceOf(lo.Address()) - inputEscrowBefore

	h.Eq(expectedDustRefund(residual), refundIn)
	h.Eq(expectedLiveRemainder(residual), remainingInput)
	h.Eq(dustMaking, actualInput+refundIn+remainingInput)
	h.Eq(aliceFooBefore-dustMaking+refundIn, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+remainingInput, foo.BalanceOf(lo.Address()))
	stillLive := remainingInput > 0
	h.OrderIndexes(stillLive, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("dust threshold boundary")
	h.Detail("requested residual in raw token units", residual)
	h.Detail("configured dust threshold in raw token units", dustLimit)

	if stillLive {
		order := lo.GetOrder(orderID)
		h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
		h.Eq(actualInput, order.FilledInput())
		h.Eq(int64(0), order.RefundedInput())
		h.Eq(remainingInput, order.RemainingInput())

		if residual != 101 {
			panic("only residual 101 should remain indexed")
		}

		testing.SetRealm(aliceRealm)
		h.Eq(remainingInput, h.Cancel(0, cur, orderID))
		h.Eq(aliceFooBefore-fillAmount, foo.BalanceOf(aliceAddr))
		h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	} else {
		h.Eq(true, lo.GetOrder(orderID) == nil)
	}

	if withdrawalHalt {
		testing.SetRealm(adminRealm)
		halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
		h.Eq(false, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))
	}
}

func expectedDustRefund(residual int64) int64 {
	if residual > 0 && residual <= dustLimit {
		return residual
	}

	return 0
}

func expectedLiveRemainder(residual int64) int64 {
	if residual > dustLimit {
		return residual
	}

	return 0
}

func runCumulativeDustCase(cur realm) {
	println("[SCENARIO] 3. A second partial fill refunds a cumulative dust remainder under the default threshold")
	h.Eq(dustLimit, lo.GetConfig().DustThreshold())
	testing.SetRealm(aliceRealm)

	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := h.Create(0, cur, fooPath, barPath, dustMaking, dustTaking, 0, time.Now().Unix()+3600)
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	ownerAllowance := foo.Allowance(aliceAddr, lo.Address())

	testing.SetRealm(keeperRealm)

	firstInput, firstOutput := h.Execute(0, cur, orderID, 6000, routePath, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)
	firstOrder := lo.GetOrder(orderID)
	h.Ok(firstOrder != nil, "the 4000-input remainder must keep the first partial fill indexed")
	h.Eq(int64(6000), firstInput)
	h.Eq(plimit.OrderStatusPartiallyFilled, firstOrder.Status(time.Now().Unix()))
	h.Eq(int64(6000), firstOrder.FilledInput())
	h.Eq(int64(0), firstOrder.RefundedInput())
	h.Eq(int64(4000), firstOrder.RemainingInput())
	h.Eq(firstOutput, firstOrder.GrossOutput())
	h.Eq(firstFee, firstOrder.ExecutionFee())
	h.Eq(aliceFooBefore-dustMaking, foo.BalanceOf(aliceAddr))
	aliceFooAfterFirst := foo.BalanceOf(aliceAddr)
	h.Eq(inputEscrowBefore+4000, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBefore+firstFee, "ProtocolFee must receive the first cumulative Limit execution fee")
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.OrderIndexes(true, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("first partial fill remains live with no input refund")
	h.Detail("filled input", firstOrder.FilledInput())
	h.Detail("remaining input", firstOrder.RemainingInput())

	secondInput, secondOutput := h.Execute(0, cur, orderID, 3950, routePath, "100")
	cumulativeOutput := firstOutput + secondOutput
	cumulativeFee := h.FeeFor(cumulativeOutput, feeRate)
	totalFilled := firstInput + secondInput
	refundIn := foo.BalanceOf(aliceAddr) - aliceFooAfterFirst
	remainingInput := foo.BalanceOf(lo.Address()) - inputEscrowBefore

	h.Eq(int64(3950), secondInput)
	h.Eq(int64(50), refundIn)
	h.Eq(int64(0), remainingInput)
	h.Eq(dustMaking, totalFilled+refundIn+remainingInput)
	h.Eq(aliceFooBefore-dustMaking+50, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+cumulativeOutput-cumulativeFee, bar.BalanceOf(aliceAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBefore+cumulativeFee, "ProtocolFee must receive the cumulative Limit execution fee")
	h.Eq(ownerAllowance, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("cumulative partial fills refund the 50-unit dust remainder")
	h.Detail("cumulative filled input", totalFilled)
	h.Detail("cumulative gross output", cumulativeOutput)
	h.Detail("cumulative execution fee", cumulativeFee)
	h.Detail("second-fill input refund", refundIn)
	println()
}

func runDustConfigUpdateCase(cur realm) {
	println("[SCENARIO] 4. Updating the threshold changes how an existing order's later residual is settled")
	testing.SetRealm(adminRealm)
	lo.SetDustThreshold(cross(cur), 0)
	h.Eq(int64(0), lo.GetConfig().DustThreshold())
	h.PrintConfig()

	testing.SetRealm(aliceRealm)

	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := h.Create(0, cur, fooPath, barPath, dustMaking, dustTaking, 0, time.Now().Unix()+3600)
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()

	testing.SetRealm(keeperRealm)

	firstInput, firstOutput := h.Execute(0, cur, orderID, dustMaking-100, routePath, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)
	h.Eq(dustMaking-100, firstInput)
	firstRefundIn := foo.BalanceOf(aliceAddr) - (aliceFooBefore - dustMaking)
	firstRemainingInput := foo.BalanceOf(lo.Address()) - inputEscrowBefore

	h.Eq(int64(0), firstRefundIn)
	h.Eq(int64(100), firstRemainingInput)
	h.Eq(dustMaking, firstInput+firstRefundIn+firstRemainingInput)
	h.Eq(int64(0), lo.GetOrder(orderID).RefundedInput())
	h.Eq(firstRemainingInput, lo.GetOrder(orderID).RemainingInput())
	h.Eq(aliceFooBefore-dustMaking, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+firstRemainingInput, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBefore+firstFee, "ProtocolFee must receive the first Limit execution fee")
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())

	testing.SetRealm(adminRealm)
	lo.SetDustThreshold(cross(cur), dustLimit)
	h.Eq(dustLimit, lo.GetConfig().DustThreshold())
	h.PrintConfig()
	h.Info("threshold restored while the existing order remains open")
	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := h.Execute(0, cur, orderID, 50, routePath, "100")
	cumulativeOutput := firstOutput + secondOutput
	cumulativeFee := h.FeeFor(cumulativeOutput, feeRate)
	totalFilled := firstInput + secondInput
	refundIn := foo.BalanceOf(aliceAddr) - (aliceFooBefore - dustMaking)
	remainingInput := foo.BalanceOf(lo.Address()) - inputEscrowBefore

	h.Eq(int64(50), secondInput)
	h.Eq(int64(50), refundIn)
	h.Eq(int64(0), remainingInput)
	h.Eq(dustMaking, totalFilled+refundIn+remainingInput)
	h.Eq(aliceFooBefore-dustMaking+refundIn, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+remainingInput, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+cumulativeOutput-cumulativeFee, bar.BalanceOf(aliceAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBefore+cumulativeFee, "ProtocolFee must receive the cumulative Limit execution fee")
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("existing order settles after threshold update")
	println()
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. The default minimum and raw-unit dust threshold govern accepted order sizes and residuals
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-004]"
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #1 by alice
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] minimum amount boundary
//     configured minimum raw amount: 100
//     accepted order amount: 100
//     rejected below-minimum amount: 99
//
// [SCENARIO] 2. Default dust handling refunds residuals through 100 and keeps larger residuals live
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9000 BAR
//     debited : 10000 FOO from alice
//     order   : #2 by alice, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #2 by keeper
//     input   : requested 9999 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 9999 FOO, gross 9940 BAR, execution fee 49 BAR
//     owner   : paid 9891 BAR to alice, input refund 1 FOO
//     total   : filled 9999 FOO, gross 9940 BAR, execution fee 49 BAR, remaining 0 FOO
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] dust threshold boundary
//     requested residual in raw token units: 1
//     configured dust threshold in raw token units: 100
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9000 BAR
//     debited : 10000 FOO from alice
//     order   : #3 by alice, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #3 by keeper
//     input   : requested 9901 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 9901 FOO, gross 9766 BAR, execution fee 48 BAR
//     owner   : paid 9718 BAR to alice, input refund 99 FOO
//     total   : filled 9901 FOO, gross 9766 BAR, execution fee 48 BAR, remaining 0 FOO
//     order   : #3 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] dust threshold boundary
//     requested residual in raw token units: 99
//     configured dust threshold in raw token units: 100
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9000 BAR
//     debited : 10000 FOO from alice
//     order   : #4 by alice, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #4 by keeper
//     input   : requested 9900 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 9900 FOO, gross 9690 BAR, execution fee 48 BAR
//     owner   : paid 9642 BAR to alice, input refund 100 FOO
//     total   : filled 9900 FOO, gross 9690 BAR, execution fee 48 BAR, remaining 0 FOO
//     order   : #4 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] dust threshold boundary
//     requested residual in raw token units: 100
//     configured dust threshold in raw token units: 100
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9000 BAR
//     debited : 10000 FOO from alice
//     order   : #5 by alice, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #5 by keeper
//     input   : requested 9899 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 9899 FOO, gross 9615 BAR, execution fee 48 BAR
//     owner   : paid 9567 BAR to alice, input refund 0 FOO
//     total   : filled 9899 FOO, gross 9615 BAR, execution fee 48 BAR, remaining 101 FOO
//     order   : #5 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 9899 FOO, refunded 0 FOO, remaining 101 FOO
//     output  : gross 9615 BAR, execution fee 48 BAR, owner net 9567 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 101 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] dust threshold boundary
//     requested residual in raw token units: 101
//     configured dust threshold in raw token units: 100
// [INFO] CancelOrder #5 by alice
//     refund  : 101 FOO
//     settled : previously filled 9899 FOO, gross 9615 BAR, execution fee 48 BAR
//     order   : #5 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9000 BAR
//     debited : 10000 FOO from alice
//     order   : #6 by alice, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #6 by keeper
//     input   : requested 10000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 10000 FOO, gross 9638 BAR, execution fee 48 BAR
//     owner   : paid 9590 BAR to alice, input refund 0 FOO
//     total   : filled 10000 FOO, gross 9638 BAR, execution fee 48 BAR, remaining 0 FOO
//     order   : #6 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] dust threshold boundary
//     requested residual in raw token units: 0
//     configured dust threshold in raw token units: 100
//
// [SCENARIO] 3. A second partial fill refunds a cumulative dust remainder under the default threshold
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9000 BAR
//     debited : 10000 FOO from alice
//     order   : #7 by alice, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #7 by keeper
//     input   : requested 6000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 6000 FOO, gross 5747 BAR, execution fee 28 BAR
//     owner   : paid 5719 BAR to alice, input refund 0 FOO
//     total   : filled 6000 FOO, gross 5747 BAR, execution fee 28 BAR, remaining 4000 FOO
//     order   : #7 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 6000 FOO, refunded 0 FOO, remaining 4000 FOO
//     output  : gross 5747 BAR, execution fee 28 BAR, owner net 5719 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 4000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] first partial fill remains live with no input refund
//     filled input: 6000
//     remaining input: 4000
// [INFO] ExecuteOrder #7 by keeper
//     input   : requested 3950 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 3950 FOO, gross 3769 BAR, execution fee 19 BAR
//     owner   : paid 3750 BAR to alice, input refund 50 FOO
//     total   : filled 9950 FOO, gross 9516 BAR, execution fee 47 BAR, remaining 0 FOO
//     order   : #7 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] cumulative partial fills refund the 50-unit dust remainder
//     cumulative filled input: 9950
//     cumulative gross output: 9516
//     cumulative execution fee: 47
//     second-fill input refund: 50
//
// [SCENARIO] 4. Updating the threshold changes how an existing order's later residual is settled
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 0 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9000 BAR
//     debited : 10000 FOO from alice
//     order   : #8 by alice, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #8 by keeper
//     input   : requested 9900 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 9900 FOO, gross 9396 BAR, execution fee 46 BAR
//     owner   : paid 9350 BAR to alice, input refund 0 FOO
//     total   : filled 9900 FOO, gross 9396 BAR, execution fee 46 BAR, remaining 100 FOO
//     order   : #8 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 10000 FOO for 9000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 9900 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 9396 BAR, execution fee 46 BAR, owner net 9350 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
// [INFO] threshold restored while the existing order remains open
// [INFO] ExecuteOrder #8 by keeper
//     input   : requested 50 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 50 FOO, gross 46 BAR, execution fee 1 BAR
//     owner   : paid 45 BAR to alice, input refund 50 FOO
//     total   : filled 9950 FOO, gross 9442 BAR, execution fee 47 BAR, remaining 0 FOO
//     order   : #8 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] existing order settles after threshold update
//
// [SCENARIO] done
