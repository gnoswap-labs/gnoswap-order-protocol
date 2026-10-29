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
	aliceAddr       = testutils.TestAddress("upgrade-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("upgrade-keeper")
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
	lo.SetExecutionFeeRate(cross(cur), 30)
	h.PrintConfig()
	println("[SCENARIO] 1. Alice's partial fill establishes the state before a same-version implementation upgrade")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)
	h.PrintOrder(orderID)
	h.PrintEscrow()

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)

	h.Eq(int64(400), firstInput)
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+firstFee {
		panic("protocol_fee must receive the order's partial execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	oldPartial := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, oldPartial.Status(time.Now().Unix()))
	h.Eq(int64(400), oldPartial.FilledInput())
	h.Eq(int64(600), oldPartial.RemainingInput())
	h.Eq(firstOutput, oldPartial.GrossOutput())
	h.Eq(firstFee, oldPartial.ExecutionFee())
	h.Info("partial fill before upgrade", "id", orderID, "input", firstInput,
		"grossOutput", firstOutput, "fee", firstFee, "remaining", oldPartial.RemainingInput())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 2. Same-version upgrade retains the live order and its cumulative settlement fields")
	testing.SetRealm(adminRealm)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	h.Eq(int64(30), lo.GetConfig().ExecutionFeeRate())
	upgradedOrder := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, upgradedOrder.Status(time.Now().Unix()))
	h.Eq(int64(400), upgradedOrder.FilledInput())
	h.Eq(int64(600), upgradedOrder.RemainingInput())
	h.Eq(int64(30), upgradedOrder.ExecutionFeeRate())
	h.Eq(firstOutput, upgradedOrder.GrossOutput())
	h.Eq(firstFee, upgradedOrder.ExecutionFee())
	partialSnapshot := *upgradedOrder
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(orderID, orders.Get(plimit.OrderKey(orderID)).(*plimit.Order).ID())
	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	h.Info("state retained after upgrade", "id", orderID,
		"status", upgradedOrder.Status(time.Now().Unix()).String(), "filled", upgradedOrder.FilledInput(),
		"remaining", upgradedOrder.RemainingInput(), "grossOutput", upgradedOrder.GrossOutput(),
		"executionFee", upgradedOrder.ExecutionFee(), "globalIndex", orders.Size(), "ownerIndex", ownerOrders.Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 3. The upgraded order completes using its original cumulative fee snapshot")
	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 600, routeArr, "100")
	totalGross := firstOutput + secondOutput
	totalFee := h.FeeFor(totalGross, upgradedOrder.ExecutionFeeRate())

	h.Eq(int64(600), secondInput)
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalGross-totalFee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+totalFee {
		panic("protocol_fee must receive the cumulative execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(int64(400), partialSnapshot.FilledInput())
	h.Eq(int64(600), partialSnapshot.RemainingInput())
	h.Eq(firstOutput, partialSnapshot.GrossOutput())
	h.Eq(firstFee, partialSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("post-upgrade completion", "id", orderID, "secondInput", secondInput,
		"cumulativeGross", totalGross, "cumulativeFee", totalFee,
		"ownerNetOutput", bar.BalanceOf(aliceAddr)-aliceBarBefore,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
}

// Output:
// [INFO] config executionFeeRate=30 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. Alice's partial fill establishes the state before a same-version implementation upgrade
// [INFO] order id=1 owner=g1w4cxwunpv3jj6ctvd93k2h6lta047h6l25lhty pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=30 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] partial fill before upgrade id=1 input=400 grossOutput=398 fee=1 remaining=600
// [INFO] order id=1 owner=g1w4cxwunpv3jj6ctvd93k2h6lta047h6l25lhty pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=30 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Same-version upgrade retains the live order and its cumulative settlement fields
// [INFO] state retained after upgrade id=1 status=PARTIALLY_FILLED filled=400 remaining=600 grossOutput=398 executionFee=1 globalIndex=1 ownerIndex=1
// [INFO] order id=1 owner=g1w4cxwunpv3jj6ctvd93k2h6lta047h6l25lhty pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=30 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. The upgraded order completes using its original cumulative fee snapshot
// [INFO] post-upgrade completion id=1 secondInput=600 cumulativeGross=996 cumulativeFee=2 ownerNetOutput=994 globalIndex=0 ownerIndex=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
