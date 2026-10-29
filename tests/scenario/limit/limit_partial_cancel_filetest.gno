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

	"gno.land/r/gnoswap/access/v1"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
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
	aliceAddr       = testutils.TestAddress("partial-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("partial-keeper")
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
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.PrintConfig()
	println("[SCENARIO] 1. Alice creates a 1000 FOO order and escrows its full principal")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.PrintOrder(orderID)
	h.PrintEscrow()
	testing.SetRealm(keeperRealm)

	println("[SCENARIO] 2. The first partial fill records cumulative input, output, and fee")

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)

	h.Eq(int64(400), firstInput)

	if firstFee <= 0 {
		panic("first partial fill must produce a fee")
	}

	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Eq(firstFee, lo.GetOrder(orderID).ExecutionFee())

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+firstFee {
		panic("protocol_fee must receive the first Limit execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 600)
	h.Info("first fill", "id", orderID, "input", firstInput, "grossOutput", firstOutput, "fee", firstFee,
		"ownerNet", bar.BalanceOf(aliceAddr)-aliceBarBefore, "remaining", lo.GetOrder(orderID).RemainingInput())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 3. With ProtocolFee collection halted, the next fill leaves its incremental fee pending")
	testing.SetRealm(adminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 300, routeArr, "100")
	totalOutput := firstOutput + secondOutput
	totalFee := h.FeeFor(totalOutput, feeRate)
	secondFee := totalFee - firstFee

	h.Eq(int64(300), secondInput)

	if secondFee <= 0 {
		panic("halted partial fill must produce an incremental fee")
	}

	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(totalFee, lo.GetOrder(orderID).ExecutionFee())
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 300)
	h.Eq(int64(50), lo.GetOrder(orderID).ExecutionFeeRate())
	h.Info("repeated fill", "id", orderID, "cumulativeInput", lo.GetOrder(orderID).FilledInput(),
		"cumulativeGross", totalOutput, "cumulativeFee", totalFee,
		"pendingFee", lo.GetPendingExecutionFeeAmount(barPath), "remaining", lo.GetOrder(orderID).RemainingInput())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 4. Alice cancels the remaining principal; deleted-order retries cannot settle twice")
	testing.SetRealm(aliceRealm)

	orderSnapshot := *lo.GetOrder(orderID)
	refundIn := lo.CancelOrder(cross(cur), orderID)
	h.Eq(int64(300), refundIn)
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 700, 0)
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(int64(700), orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(int64(300), orderSnapshot.RemainingInput())
	h.Eq(totalOutput, orderSnapshot.GrossOutput())
	h.Eq(totalFee, orderSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("owner cancellation", "id", orderID, "refund", refundIn, "filled", orderSnapshot.FilledInput(),
		"cumulativeGross", orderSnapshot.GrossOutput(), "cumulativeFee", orderSnapshot.ExecutionFee(),
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size(),
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore,
		"pendingFee", lo.GetPendingExecutionFeeAmount(barPath))
	h.PrintOrder(orderID)
	h.PrintEscrow()

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	testing.SetRealm(keeperRealm)

	protocolFeeAfterCancel := bar.BalanceOf(protocolFeeAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 100, routeArr, "100")
	})
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeAfterCancel, bar.BalanceOf(protocolFeeAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("settlement retries unchanged", "id", orderID, "ownerInputDebit", aliceFooBefore-foo.BalanceOf(aliceAddr),
		"ownerNetOutput", bar.BalanceOf(aliceAddr)-aliceBarBefore, "pendingFee", lo.GetPendingExecutionFeeAmount(barPath),
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintEscrow()
}

// Output:
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. Alice creates a 1000 FOO order and escrows its full principal
// [INFO] order id=1 owner=g1wpshyarfv9kz6ctvd93k2h6lta047h6lylnv0w pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. The first partial fill records cumulative input, output, and fee
// [INFO] first fill id=1 input=400 grossOutput=398 fee=1 ownerNet=397 remaining=600
// [INFO] order id=1 owner=g1wpshyarfv9kz6ctvd93k2h6lta047h6lylnv0w pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. With ProtocolFee collection halted, the next fill leaves its incremental fee pending
// [INFO] repeated fill id=1 cumulativeInput=700 cumulativeGross=696 cumulativeFee=3 pendingFee=2 remaining=300
// [INFO] order id=1 owner=g1wpshyarfv9kz6ctvd93k2h6lta047h6lylnv0w pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=700 refunded=0 remaining=300 gross=696 executionFee=3 ownerNet=693 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=300 BAR=2 pendingFeeFOO=0 pendingFeeBAR=2
// [SCENARIO] 4. Alice cancels the remaining principal; deleted-order retries cannot settle twice
// [INFO] owner cancellation id=1 refund=300 filled=700 cumulativeGross=696 cumulativeFee=3 globalIndex=0 ownerIndex=0 inputEscrowDelta=0 pendingFee=2
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=2 pendingFeeFOO=0 pendingFeeBAR=2
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-010]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] settlement retries unchanged id=1 ownerInputDebit=700 ownerNetOutput=693 pendingFee=2 globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=2 pendingFeeFOO=0 pendingFeeBAR=2
