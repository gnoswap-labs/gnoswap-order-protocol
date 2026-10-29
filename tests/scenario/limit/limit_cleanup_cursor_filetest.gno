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
	aliceAddr       = testutils.TestAddress("cursor-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("cursor-keeper")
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
	lo.SetMaxCleanupBatchSize(cross(cur), 2)
	h.Eq(int64(2), lo.GetConfig().MaxCleanupBatchSize())
	h.PrintConfig()
	println("[SCENARIO] 1. Alice creates one future-expiring order and two orders that expire together")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	liveExpiry := time.Now().Unix() + 86400
	liveID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, liveExpiry)
	expiry := time.Now().Unix() + 600
	firstExpiredID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)
	lastExpiredID := lo.CreateOrder(cross(cur), fooPath, barPath, 2000, 1800, 0, expiry)

	h.Eq(uint64(1), liveID)
	h.Eq(uint64(2), firstExpiredID)
	h.Eq(uint64(3), lastExpiredID)
	h.Eq(liveExpiry, lo.GetOrder(liveID).ExpiresAt())
	h.Eq(3, lo.GetOrders().Size())
	h.Eq(3, lo.GetOrdersByOwner().Size())
	h.Info("created cleanup set", "liveID", liveID, "firstExpiredID", firstExpiredID,
		"lastExpiredID", lastExpiredID, "globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(liveID)
	h.PrintOrder(firstExpiredID)
	h.PrintOrder(lastExpiredID)
	h.PrintEscrow()

	println("[SCENARIO] 2. Cleanup page one removes the first expired order and returns its cursor")
	testing.SkipHeights(121)

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(firstExpiredID), cursor)
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(liveID).Status(time.Now().Unix()))
	h.Eq(true, lo.GetOrder(firstExpiredID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(firstExpiredID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, firstExpiredID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(lastExpiredID)))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 3000, 3000)
	h.Info("cleanup page one", "ordersRefunded", expired, "cursor", cursor,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size(),
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.PrintOrder(firstExpiredID)
	h.PrintEscrow()

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 1)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(lastExpiredID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(lastExpiredID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, lastExpiredID)))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	h.Info("cleanup page two", "ordersRefunded", expired, "cursor", cursor,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size(),
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.PrintOrder(lastExpiredID)
	h.PrintEscrow()

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), lastExpiredID, 10)
	h.Eq(0, expired)
	h.Eq(uint64(0), cursor)
	expired, cursor = lo.CleanupExpiredOrders(cross(cur), 0, 0)
	h.Eq(0, expired)
	h.Eq(uint64(0), cursor)

	println("[SCENARIO] 3. Resuming after a deleted cursor preserves the future order")

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	h.Eq(true, orders.Has(plimit.OrderKey(liveID)))
	h.Eq(true, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, liveID)))
	h.Eq(true, lo.GetOrder(firstExpiredID) == nil)
	h.Eq(true, lo.GetOrder(lastExpiredID) == nil)
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(liveID).Status(time.Now().Unix()))
	h.Eq(true, lo.GetOrder(liveID).IsActive(time.Now().Unix()))
	h.Info("future order remains live after cleanup", "id", liveID,
		"status", lo.GetOrder(liveID).Status(time.Now().Unix()).String(),
		"globalIndex", orders.Size(), "ownerIndex", ownerOrders.Size())
	h.PrintOrder(liveID)
	h.PrintEscrow()

	testing.SetRealm(keeperRealm)

	println("[SCENARIO] 4. The future order remains executable and cancellable")

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(liveID).ExecutionFeeRate()
	actualInput, grossOutput := lo.ExecuteOrder(cross(cur), liveID, 400, routeArr, "100")
	fee := h.FeeFor(grossOutput, feeRate)

	h.Eq(int64(400), actualInput)
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(liveID).Status(time.Now().Unix()))
	h.Eq(int64(400), lo.GetOrder(liveID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(liveID).RemainingInput())
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+fee {
		panic("protocol_fee must receive the future-expiry order's execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.PrintOrder(liveID)
	h.PrintEscrow()

	testing.SetRealm(aliceRealm)

	refundIn := lo.CancelOrder(cross(cur), liveID)
	h.Eq(int64(600), refundIn)
	h.Eq(true, lo.GetOrder(liveID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(liveID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, liveID)))
	h.Eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Info("future order cancellation", "id", liveID, "refund", refundIn,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size(),
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.PrintOrder(liveID)
	h.PrintEscrow()
}

// Output:
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=2
// [SCENARIO] 1. Alice creates one future-expiring order and two orders that expire together
// [INFO] created cleanup set liveID=1 firstExpiredID=2 lastExpiredID=3 globalIndex=3 ownerIndex=3
// [INFO] order id=1 owner=g1vd6hyum0wgkkzmrfvdj47h6lta047h6llsx8rl pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=3 ownerIndex=3
// [INFO] order id=2 owner=g1vd6hyum0wgkkzmrfvdj47h6lta047h6llsx8rl pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234568490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=3 ownerIndex=3
// [INFO] order id=3 owner=g1vd6hyum0wgkkzmrfvdj47h6lta047h6llsx8rl pair=FOO>BAR status=OPEN making=2000 taking=1800 slippageBps=0 executionFeeRate=50 expiresAt=1234568490 filled=0 refunded=0 remaining=2000 gross=0 executionFee=0 ownerNet=0 globalIndex=3 ownerIndex=3
// [INFO] escrow FOO=4000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Cleanup page one removes the first expired order and returns its cursor
// [INFO] cleanup page one ordersRefunded=1 cursor=2 globalIndex=2 ownerIndex=2 inputEscrowDelta=3000
// [INFO] order id=2 status=removed globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=3000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] cleanup page two ordersRefunded=1 cursor=0 globalIndex=1 ownerIndex=1 inputEscrowDelta=1000
// [INFO] order id=3 status=removed globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Resuming after a deleted cursor preserves the future order
// [INFO] future order remains live after cleanup id=1 status=OPEN globalIndex=1 ownerIndex=1
// [INFO] order id=1 owner=g1vd6hyum0wgkkzmrfvdj47h6lta047h6llsx8rl pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. The future order remains executable and cancellable
// [INFO] order id=1 owner=g1vd6hyum0wgkkzmrfvdj47h6lta047h6llsx8rl pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] future order cancellation id=1 refund=600 globalIndex=0 ownerIndex=0 inputEscrowDelta=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
