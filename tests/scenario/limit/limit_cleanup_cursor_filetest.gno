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
	println("[SCENARIO] Bounded cleanup resumes from a deleted cursor and keeps a future-expiring order live")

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
	println("[INFO] created IDs:", liveID, firstExpiredID, lastExpiredID, "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	testing.SkipHeights(121)

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(firstExpiredID), cursor)
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(liveID).Status(time.Now().Unix()))
	h.Eq(true, lo.GetOrder(firstExpiredID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(firstExpiredID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, firstExpiredID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(lastExpiredID)))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 3000, 3000)
	println("[INFO] cleanup page 1: refunded", expired, "cursor", cursor, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBefore)

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 1)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(lastExpiredID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(lastExpiredID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, lastExpiredID)))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	println("[INFO] cleanup page 2: refunded", expired, "cursor", cursor, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBefore)

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), lastExpiredID, 10)
	h.Eq(0, expired)
	h.Eq(uint64(0), cursor)
	expired, cursor = lo.CleanupExpiredOrders(cross(cur), 0, 0)
	h.Eq(0, expired)
	h.Eq(uint64(0), cursor)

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
	println("[EXPECTED] after cleanup: future-expiring order", liveID, "remains", lo.GetOrder(liveID).Status(time.Now().Unix()), "live indexes", orders.Size(), ownerOrders.Size())

	testing.SetRealm(keeperRealm)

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
	println("[RESULT] finite-expiry order remained executable and cancellable; refund", refundIn, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
}

// Output:
// [SCENARIO] Bounded cleanup resumes from a deleted cursor and keeps a future-expiring order live
// [INFO] created IDs: 1 2 3 live indexes: 3 3
// [INFO] cleanup page 1: refunded 1 cursor 2 live indexes 2 2 input escrow delta 3000
// [INFO] cleanup page 2: refunded 1 cursor 0 live indexes 1 1 input escrow delta 1000
// [EXPECTED] after cleanup: future-expiring order 1 remains OPEN live indexes 1 1
// [RESULT] finite-expiry order remained executable and cancellable; refund 600 live indexes 0 0 input escrow delta 0
