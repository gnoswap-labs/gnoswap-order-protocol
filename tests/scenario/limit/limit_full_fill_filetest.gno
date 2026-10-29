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
	aliceAddr       = testutils.TestAddress("fill-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("fill-keeper")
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
	println("[SCENARIO] 1. Admin configures the minimum order size and rejects invalid values")
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	testing.SetRealm(keeperRealm)
	h.Aborts(0, cur, "unauthorized", func() {
		lo.SetMinMakingAmount(cross(cur), 1000)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	testing.SetRealm(adminRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetMinMakingAmount(cross(cur), 0)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetMinMakingAmount(cross(cur), -1)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	lo.SetMinMakingAmount(cross(cur), 1000)
	h.Eq(int64(1000), lo.GetConfig().MinMakingAmount())
	h.PrintConfig()
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] 2. Alice's undersized order is rejected before valid orders are created")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	allowanceBeforeRejectedCreate := foo.Allowance(aliceAddr, lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-004]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 999, 900, 0, time.Now().Unix()+3600)
	})
	h.Eq(aliceFooBefore, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrder(1) == nil)
	h.Info("undersized create rejected", "requestedInput", int64(999),
		"ownerInputDelta", aliceFooBefore-foo.BalanceOf(aliceAddr),
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	secondOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(uint64(1), orderID)
	h.Eq(uint64(2), secondOrderID)
	h.Eq(int64(1000), lo.GetOrder(orderID).MakingAmount())
	h.Eq(int64(1000), lo.GetOrder(secondOrderID).MakingAmount())
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 2000)
	h.PrintOrder(orderID)
	h.PrintOrder(secondOrderID)
	h.PrintEscrow()

	testing.SetRealm(adminRealm)
	lo.SetMinMakingAmount(cross(cur), 2000)
	h.Eq(int64(2000), lo.GetConfig().MinMakingAmount())
	h.PrintConfig()
	testing.SetRealm(keeperRealm)

	println("[SCENARIO] 3. The admin raises the minimum; the keeper fully settles the first order")

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	actualInput, grossOutput := lo.ExecuteOrder(cross(cur), orderID, 1000, routeArr, "100")
	fee := h.FeeFor(grossOutput, feeRate)

	h.Eq(int64(1000), actualInput)
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+fee {
		panic("protocol_fee must receive the full-fill execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 1000)
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Info("full fill", "id", orderID, "input", actualInput, "grossOutput", grossOutput, "fee", fee,
		"ownerNet", bar.BalanceOf(aliceAddr)-aliceBarBefore, "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	testing.SetRealm(keeperRealm)

	protocolFeeAfterFill := bar.BalanceOf(protocolFeeAddr)

	println("[SCENARIO] 4. The settled order rejects replay; the second order is partially filled then cancelled")
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 1, routeArr, "100")
	})
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeAfterFill, bar.BalanceOf(protocolFeeAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 1000)
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(secondOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, secondOrderID)))

	partialInput, _ := lo.ExecuteOrder(cross(cur), secondOrderID, 400, routeArr, "100")
	h.Eq(int64(400), partialInput)
	h.Eq(int64(400), lo.GetOrder(secondOrderID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(secondOrderID).RemainingInput())
	h.PrintOrder(secondOrderID)
	h.PrintEscrow()
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(int64(2000), lo.GetConfig().MinMakingAmount())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	testing.SetRealm(aliceRealm)
	h.Eq(int64(600), lo.CancelOrder(cross(cur), secondOrderID))
	h.Eq(true, lo.GetOrder(secondOrderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(secondOrderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, secondOrderID)))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1400, 0)
	h.PrintOrder(secondOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 5. A new order receives the next ID after both earlier settlements")

	nextOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 2000, 1800, 0, time.Now().Unix()+3600)
	h.Eq(uint64(3), nextOrderID)
	h.Eq(int64(2000), lo.GetOrder(nextOrderID).MakingAmount())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Info("next order after settlement", "id", nextOrderID, "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size(), "inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.PrintOrder(nextOrderID)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Admin configures the minimum order size and rejects invalid values
// [EXPECT] abort contains="unauthorized"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-021]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-021]"
// [INFO] config executionFeeRate=15 minMakingAmount=1000 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 2. Alice's undersized order is rejected before valid orders are created
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-004]"
// [INFO] undersized create rejected requestedInput=999 ownerInputDelta=0 inputEscrowDelta=0 globalIndex=0 ownerIndex=0
// [INFO] order id=1 owner=g1ve5kcmpdv9kxjcm9ta047h6lta047h6l6dg3ss pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] order id=2 owner=g1ve5kcmpdv9kxjcm9ta047h6lta047h6l6dg3ss pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=2000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] config executionFeeRate=15 minMakingAmount=2000 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 3. The admin raises the minimum; the keeper fully settles the first order
// [INFO] full fill id=1 input=1000 grossOutput=997 fee=1 ownerNet=996 globalIndex=1 ownerIndex=1
// [INFO] order id=1 status=removed globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. The settled order rejects replay; the second order is partially filled then cancelled
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] order id=2 owner=g1ve5kcmpdv9kxjcm9ta047h6lta047h6l6dg3ss pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=0 ownerNet=398 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 5. A new order receives the next ID after both earlier settlements
// [INFO] next order after settlement id=3 globalIndex=1 ownerIndex=1 inputEscrowDelta=2000
// [INFO] order id=3 owner=g1ve5kcmpdv9kxjcm9ta047h6lta047h6l6dg3ss pair=FOO>BAR status=OPEN making=2000 taking=1800 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=2000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=2000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
