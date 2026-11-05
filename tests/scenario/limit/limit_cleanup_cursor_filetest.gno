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

type cleanupCursorState struct {
	aliceFooBefore, aliceBarBefore        int64
	protocolFeeBarBefore, keeperBarBefore int64
	inputEscrowBefore, outputEscrowBefore int64
	liveID, firstExpiredID, lastExpiredID uint64
}

func main(cur realm) {
	setupCleanupCursor(cur)

	state := &cleanupCursorState{}
	createCleanupCursorSet(cur, state)
	cleanupCursorPages(cur, state)
	verifyCursorResume(cur, state)
	executeAndCancelFutureOrder(cur, state)
	println("[SCENARIO] done")
}

func setupCleanupCursor(cur realm) {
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
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "alice")
	h.RegisterName(keeperAddr, "keeper")
	h.PrintConfig()
}

func createCleanupCursorSet(cur realm, state *cleanupCursorState) {
	println("[SCENARIO] 1. Alice creates one future-expiring order and two orders that expire together")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	state.aliceFooBefore = foo.BalanceOf(aliceAddr)
	state.aliceBarBefore = bar.BalanceOf(aliceAddr)
	state.protocolFeeBarBefore = bar.BalanceOf(protocolFeeAddr)
	state.keeperBarBefore = bar.BalanceOf(keeperAddr)
	state.inputEscrowBefore = foo.BalanceOf(lo.Address())
	state.outputEscrowBefore = bar.BalanceOf(lo.Address())
	liveExpiry := time.Now().Unix() + 86400
	state.liveID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, liveExpiry)
	expiry := time.Now().Unix() + 600
	state.firstExpiredID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)
	state.lastExpiredID = h.Create(0, cur, fooPath, barPath, 2000, 1800, 0, expiry)

	h.Eq(uint64(1), state.liveID)
	h.Eq(uint64(2), state.firstExpiredID)
	h.Eq(uint64(3), state.lastExpiredID)
	h.Eq(liveExpiry, lo.GetOrder(state.liveID).ExpiresAt())
	h.Eq(3, lo.GetOrders().Size())
	h.Eq(3, lo.GetOrdersByOwner().Size())
	h.Info("submitted cleanup set")
	h.Detail("orders submitted", lo.GetOrders().Size())
	println()
}

func cleanupCursorPages(cur realm, state *cleanupCursorState) {
	println("[SCENARIO] 2. Cleanup page one removes the first expired order and returns its cursor")
	testing.SkipHeights(121)

	expired, cursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(state.firstExpiredID), cursor)
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(state.liveID).Status(time.Now().Unix()))
	h.Eq(true, lo.GetOrder(state.firstExpiredID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(state.firstExpiredID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, state.firstExpiredID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.lastExpiredID)))
	h.PrincipalEscrow(state.aliceFooBefore, foo.BalanceOf(aliceAddr), state.inputEscrowBefore, foo.BalanceOf(lo.Address()), 3000, 3000)
	h.Info("first cursor page")
	h.PrintOrder(state.firstExpiredID)

	expired, cursor = h.Cleanup(0, cur, cursor, 1)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(state.lastExpiredID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(state.lastExpiredID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, state.lastExpiredID)))
	h.PrincipalEscrow(state.aliceFooBefore, foo.BalanceOf(aliceAddr), state.inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	h.Info("second cursor page")
	h.PrintOrder(state.lastExpiredID)

	expired, cursor = h.Cleanup(0, cur, state.lastExpiredID, 10)
	h.Eq(0, expired)
	h.Eq(uint64(0), cursor)
	expired, cursor = h.Cleanup(0, cur, 0, 0)
	h.Eq(0, expired)
	h.Eq(uint64(0), cursor)
	println()
}

func verifyCursorResume(cur realm, state *cleanupCursorState) {
	println("[SCENARIO] 3. Resuming after a deleted cursor preserves the future order")

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	h.Eq(true, orders.Has(plimit.OrderKey(state.liveID)))
	h.Eq(true, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, state.liveID)))
	h.Eq(true, lo.GetOrder(state.firstExpiredID) == nil)
	h.Eq(true, lo.GetOrder(state.lastExpiredID) == nil)
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(state.liveID).Status(time.Now().Unix()))
	h.Eq(true, lo.GetOrder(state.liveID).IsActive(time.Now().Unix()))
	h.Info("future order survives cleanup")
	h.Detail("live order", state.liveID)
	h.Detail("status", lo.GetOrder(state.liveID).Status(time.Now().Unix()).String())
	h.Detail("global index entries", orders.Size())
	h.Detail("owner index entries", ownerOrders.Size())
	h.PrintOrder(state.liveID)
	println()
}

func executeAndCancelFutureOrder(cur realm, state *cleanupCursorState) {
	testing.SetRealm(keeperRealm)
	println("[SCENARIO] 4. The future order remains executable and cancellable")

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(state.liveID).ExecutionFeeRate()
	actualInput, grossOutput := h.Execute(0, cur, state.liveID, 400, routeArr, "100")
	fee := h.FeeFor(grossOutput, feeRate)

	h.Eq(int64(400), actualInput)
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.liveID).Status(time.Now().Unix()))
	h.Eq(int64(400), lo.GetOrder(state.liveID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(state.liveID).RemainingInput())
	h.Eq(state.aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < state.protocolFeeBarBefore+fee {
		panic("protocol_fee must receive the future-expiry order's execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(state.outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(state.inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(state.keeperBarBefore, bar.BalanceOf(keeperAddr))

	testing.SetRealm(aliceRealm)

	refundIn := h.Cancel(0, cur, state.liveID)
	h.Eq(int64(600), refundIn)
	h.Eq(true, lo.GetOrder(state.liveID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.liveID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, state.liveID)))
	h.Eq(state.aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	h.Eq(state.inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(state.aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(state.outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(state.keeperBarBefore, bar.BalanceOf(keeperAddr))
	println()
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 2 orders examined per page
// [SCENARIO] 1. Alice creates one future-expiring order and two orders that expire together
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #2 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 2000 FOO, minimum output 1800 BAR
//     debited : 2000 FOO from alice
//     order   : #3 by alice, FOO -> BAR, OPEN
//     terms   : 2000 FOO for 1800 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 2000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 4000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] submitted cleanup set
//     orders submitted: 3
//
// [SCENARIO] 2. Cleanup page one removes the first expired order and returns its cursor
// [INFO] CleanupExpiredOrders by alice
//     input   : after order #0, requested 10 orders
//     result  : 1 orders refunded, next cursor 2
//     indexes : 2 global, 2 owner entries
//     escrow  : 3000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] first cursor page
//     order   : #2 removed
//     indexes : 2 global, 2 owner entries
// [INFO] CleanupExpiredOrders by alice
//     input   : after order #2, requested 1 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] second cursor page
//     order   : #3 removed
//     indexes : 1 global, 1 owner entries
// [INFO] CleanupExpiredOrders by alice
//     input   : after order #3, requested 10 orders
//     result  : 0 orders refunded, next cursor 0
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CleanupExpiredOrders by alice
//     input   : after order #0, requested 0 orders
//     result  : 0 orders refunded, next cursor 0
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Resuming after a deleted cursor preserves the future order
// [INFO] future order survives cleanup
//     live order: 1
//     status  : OPEN
//     global index entries: 1
//     owner index entries: 1
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//
// [SCENARIO] 4. The future order remains executable and cancellable
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 400 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 400 FOO, gross 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to alice, input refund 0 FOO
//     total   : filled 400 FOO, gross 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #1 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #1 by alice
//     refund  : 600 FOO
//     settled : previously filled 400 FOO, gross 398 BAR, execution fee 1 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
