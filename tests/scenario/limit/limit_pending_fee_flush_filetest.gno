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
	protocolHalt "gno.land/r/gnoswap/halt/v1"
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
	aliceAddr       = testutils.TestAddress("pending-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("pending-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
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
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	router.SetSwapFee(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.PrintConfig()
	println("[SCENARIO] 1. Admin halts ProtocolFee collection and configures the execution fee")

	println("[SCENARIO] 2. Alice partially fills an order while fee collection is halted")
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	firstOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), firstOrderID)
	h.PrintOrder(firstOrderID)
	h.PrintEscrow()

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(firstOrderID).ExecutionFeeRate()
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), firstOrderID, 400, routeArr, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)

	h.Eq(int64(400), firstInput)
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Info("halted fee accrual", "id", firstOrderID, "input", firstInput, "grossOutput", firstOutput,
		"pendingFee", lo.GetPendingExecutionFeeAmount(barPath),
		"remaining", lo.GetOrder(firstOrderID).RemainingInput())
	h.PrintOrder(firstOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 3. Cancelling the order removes principal but preserves its pending fee")
	testing.SetRealm(aliceRealm)

	refundIn := lo.CancelOrder(cross(cur), firstOrderID)
	h.Eq(int64(600), refundIn)
	h.Eq(true, lo.GetOrder(firstOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, firstOrderID)))
	h.Eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Info("deleted order retains pending fee", "id", firstOrderID, "refund", refundIn,
		"pendingFee", lo.GetPendingExecutionFeeAmount(barPath),
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.PrintOrder(firstOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 4. A later fill flushes the pending fee exactly once")
	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeRate(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	h.PrintConfig()
	testing.SetRealm(aliceRealm)

	secondOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(2), secondOrderID)
	h.Eq(int64(0), lo.GetOrder(secondOrderID).ExecutionFeeRate())
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.PrintOrder(secondOrderID)
	h.PrintEscrow()
	testing.SetRealm(keeperRealm)

	protocolFeeBarBeforeFlush := bar.BalanceOf(protocolFeeAddr)
	pendingBeforeFlush := lo.GetPendingExecutionFeeAmount(barPath)
	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), secondOrderID, 1000, routeArr, "100")
	h.Eq(int64(1000), secondInput)
	h.Eq(aliceFooBefore-1400, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+firstOutput-firstFee+secondOutput, bar.BalanceOf(aliceAddr))
	h.Eq(pendingBeforeFlush, bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush)
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(secondOrderID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("pending fee flushed", "sourceOrderID", firstOrderID, "flushOrderID", secondOrderID,
		"input", secondInput, "grossOutput", secondOutput,
		"ownerNetOutput", bar.BalanceOf(aliceAddr)-aliceBarBefore,
		"pendingBefore", pendingBeforeFlush,
		"protocolFeeDelta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush,
		"pendingAfter", lo.GetPendingExecutionFeeAmount(barPath), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(secondOrderID)
	h.PrintEscrow()
}

// Output:
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. Admin halts ProtocolFee collection and configures the execution fee
// [SCENARIO] 2. Alice partially fills an order while fee collection is halted
// [INFO] order id=1 owner=g1wpjkuerfdenj6ctvd93k2h6lta047h6l3j0wu8 pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] halted fee accrual id=1 input=400 grossOutput=398 pendingFee=1 remaining=600
// [INFO] order id=1 owner=g1wpjkuerfdenj6ctvd93k2h6lta047h6l3j0wu8 pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=1 pendingFeeFOO=0 pendingFeeBAR=1
// [SCENARIO] 3. Cancelling the order removes principal but preserves its pending fee
// [INFO] deleted order retains pending fee id=1 refund=600 pendingFee=1 inputEscrowDelta=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=1 pendingFeeFOO=0 pendingFeeBAR=1
// [SCENARIO] 4. A later fill flushes the pending fee exactly once
// [INFO] config executionFeeRate=0 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] order id=2 owner=g1wpjkuerfdenj6ctvd93k2h6lta047h6l3j0wu8 pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=0 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=1 pendingFeeFOO=0 pendingFeeBAR=1
// [INFO] pending fee flushed sourceOrderID=1 flushOrderID=2 input=1000 grossOutput=998 ownerNetOutput=1395 pendingBefore=1 protocolFeeDelta=1 pendingAfter=0 globalIndex=0 ownerIndex=0
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
