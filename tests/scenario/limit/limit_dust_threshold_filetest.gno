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
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
	routePath       = fooPath + ":" + barPath + ":500"
)

func main(cur realm) {
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)

	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	h.Eq(dustLimit, lo.GetConfig().DustThreshold())
	h.PrintConfig()
	println("[SCENARIO] 1. The default minimum and raw-unit dust threshold govern accepted order sizes and residuals")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	inputEscrowBeforeMinimum := foo.BalanceOf(lo.Address())
	aliceFooBeforeMinimum := foo.BalanceOf(aliceAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-004]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 99, 90, 0, time.Now().Unix()+3600)
	})
	minimumOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Eq(int64(100), lo.GetOrder(minimumOrderID).MakingAmount())
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	h.Eq(int64(100), lo.CancelOrder(cross(cur), minimumOrderID))
	h.Eq(aliceFooBeforeMinimum, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBeforeMinimum, foo.BalanceOf(lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("minimum amount boundary", "acceptedMaking", lo.GetOrder(minimumOrderID).MakingAmount(),
		"rejectedMaking", int64(99), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size(), "inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBeforeMinimum)

	println("[SCENARIO] 2. Default dust handling refunds residuals through 100 and keeps larger residuals live")
	runDefaultDustCase(cur, 1, false)
	runDefaultDustCase(cur, 99, false)
	runDefaultDustCase(cur, 100, true)
	runDefaultDustCase(cur, 101, false)
	runDefaultDustCase(cur, 0, false)
	runDustConfigUpdateCase(cur)
}

func runDefaultDustCase(cur realm, residual int64, withdrawalHalt bool) {
	testing.SetRealm(aliceRealm)

	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, dustMaking, dustTaking, 0, time.Now().Unix()+3600)
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	h.PrintOrder(orderID)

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

	actualInput, grossOutput := lo.ExecuteOrder(cross(cur), orderID, fillAmount, routePath, "100")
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
	liveGlobalCount, liveOwnerCount := lo.GetOrders().Size(), lo.GetOrdersByOwner().Size()
	h.OrderIndexes(stillLive, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))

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
		h.Eq(remainingInput, lo.CancelOrder(cross(cur), orderID))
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

	h.Info("dust settlement", "id", orderID, "requestedResidual", residual, "fillRequested", fillAmount,
		"inputFilled", actualInput, "grossOutput", grossOutput, "fee", fee,
		"ownerNetOutput", bar.BalanceOf(aliceAddr)-aliceBarBefore,
		"ownerInputRefund", refundIn, "remainingInputEscrow", remainingInput,
		"globalIndex", liveGlobalCount, "ownerIndex", liveOwnerCount)
	h.PrintOrder(orderID)
	h.PrintEscrow()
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

func runDustConfigUpdateCase(cur realm) {
	println("[SCENARIO] 3. Updating the threshold changes how an existing order's later residual is settled")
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
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, dustMaking, dustTaking, 0, time.Now().Unix()+3600)
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	h.PrintOrder(orderID)

	testing.SetRealm(keeperRealm)

	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, dustMaking-100, routePath, "100")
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

	h.PrintOrder(orderID)
	h.PrintEscrow()
	testing.SetRealm(adminRealm)
	lo.SetDustThreshold(cross(cur), dustLimit)
	h.Eq(dustLimit, lo.GetConfig().DustThreshold())
	h.PrintConfig()
	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 50, routePath, "100")
	cumulativeOutput := firstOutput + secondOutput
	cumulativeFee := h.FeeFor(cumulativeOutput, feeRate)
	secondFee := cumulativeFee - firstFee
	totalFilled := firstInput + secondInput
	refundIn := foo.BalanceOf(aliceAddr) - (aliceFooBefore - dustMaking)
	remainingInput := foo.BalanceOf(lo.Address()) - inputEscrowBefore

	h.PrintOrder(orderID)
	h.Eq(int64(50), secondInput)
	h.Eq(int64(50), refundIn)
	h.Eq(int64(0), remainingInput)
	h.Eq(dustMaking, totalFilled+refundIn+remainingInput)
	h.Eq(aliceFooBefore-dustMaking+refundIn, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+remainingInput, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+cumulativeOutput-cumulativeFee, bar.BalanceOf(aliceAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBefore+cumulativeFee, "ProtocolFee must receive the cumulative Limit execution fee")
	h.Eq(firstFee+secondFee, cumulativeFee)
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("existing order after threshold update", "id", orderID, "firstInput", firstInput,
		"firstGrossOutput", firstOutput, "firstFee", firstFee, "secondInput", secondInput,
		"secondGrossOutput", secondOutput, "secondFee", secondFee, "cumulativeInput", totalFilled,
		"ownerInputRefund", refundIn, "remainingInputEscrow", remainingInput,
		"pendingFee", lo.GetPendingExecutionFeeAmount(barPath), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
}

// Output:
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. The default minimum and raw-unit dust threshold govern accepted order sizes and residuals
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-004]"

// Error:
// runtime error: nil pointer dereference
