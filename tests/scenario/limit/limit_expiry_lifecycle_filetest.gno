// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	bar "gno.land/r/onbloc/bar"
	foo "gno.land/r/onbloc/foo"
)

const (
	fooPath    = "gno.land/r/onbloc/foo.FOO"
	barPath    = "gno.land/r/onbloc/bar.BAR"
	maxApprove = 9223372036854775806
)

var (
	adminAddr       = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	aliceAddr       = testutils.TestAddress("expiry-alice")
	keeperAddr      = testutils.TestAddress("expiry-keeper")
	cleanerAddr     = testutils.TestAddress("expiry-cleaner")
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperRealm     = testing.NewUserRealm(keeperAddr)

	routePath            = fooPath + ":" + barPath + ":500"
	orderID              uint64
	aliceFooBefore       int64
	aliceBarBefore       int64
	protocolFeeBarBefore int64
	keeperBarBefore      int64
	inputEscrowBefore    int64
	outputEscrowBefore   int64
	grossOutput          int64
	fee                  int64
	partialSnapshot      plimit.Order
)

func main(cur realm) {
	setupExpiryLifecycle(cur)
	scenarioPartialFillBeforeExpiry(cur)
	scenarioExpiredFillRejected(cur)
	scenarioExpiredCleanup(cur)
	println("[SCENARIO] done")
}

func setupExpiryLifecycle(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "Alice")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(cleanerAddr, "cleaner")
	h.RegisterName(protocolFeeAddr, "ProtocolFee")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.PrintConfig()
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)

	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), maxApprove)

	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore = bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore = bar.BalanceOf(keeperAddr)
	inputEscrowBefore = foo.BalanceOf(lo.Address())
	outputEscrowBefore = bar.BalanceOf(lo.Address())
}

func scenarioPartialFillBeforeExpiry(cur realm) {
	println("[SCENARIO] 1. Alice creates a 1000 FOO order and the keeper partially fills 400 before expiry")

	orderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+600)

	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Eq(int64(50), lo.GetOrder(orderID).ExecutionFeeRate())

	testing.SetRealm(keeperRealm)

	actualInput, output := h.Execute(0, cur, orderID, 400, routePath, "100")
	grossOutput = output
	fee = h.FeeFor(grossOutput, lo.GetOrder(orderID).ExecutionFeeRate())
	h.Eq(int64(400), actualInput)
	h.Ok(fee > 0, "partial execution must accrue a positive execution fee")
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBarBefore+fee, "protocol_fee must receive the Limit execution fee")
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	partialSnapshot = *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partialSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(400), partialSnapshot.FilledInput())
	h.Eq(int64(600), partialSnapshot.RemainingInput())
	h.Eq(grossOutput, partialSnapshot.GrossOutput())
	h.Eq(fee, partialSnapshot.ExecutionFee())
	h.Eq(int64(0), partialSnapshot.RefundedInput())
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore)
	println()
}

func scenarioExpiredFillRejected(cur realm) {
	println("[SCENARIO] 2. Expiry rejects another fill without changing the partial fill, fee, custody, or indexes")
	testing.SkipHeights(121)
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(orderID).Status(time.Now().Unix()))

	protocolFeeAfterPartial := bar.BalanceOf(protocolFeeAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 100, routePath, "100")
	})

	orderAfterRejection := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusExpired, orderAfterRejection.Status(time.Now().Unix()))
	h.Eq(int64(400), orderAfterRejection.FilledInput())
	h.Eq(int64(600), orderAfterRejection.RemainingInput())
	h.Eq(grossOutput, orderAfterRejection.GrossOutput())
	h.Eq(fee, orderAfterRejection.ExecutionFee())
	h.Eq(int64(0), orderAfterRejection.RefundedInput())
	h.Eq(true, lo.GetOrder(orderID) != nil)
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeAfterPartial, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(partialSnapshot.FilledInput(), orderAfterRejection.FilledInput())
	h.Info("Expired fill rejection leaves the partial settlement unchanged")
	h.Detail("Order indexes", lo.GetOrders().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
	println()
}

func scenarioExpiredCleanup(cur realm) {
	println("[SCENARIO] 3. Cleanup refunds the remaining 600 FOO once and deletes both order indexes")
	testing.SetRealm(testing.NewUserRealm(cleanerAddr))

	expiredCount, cursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(1, expiredCount)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	h.Eq(int64(400), partialSnapshot.FilledInput())
	h.Eq(int64(0), partialSnapshot.RefundedInput())
	h.Eq(int64(600), partialSnapshot.RemainingInput())
	h.Eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBarBefore+fee, "cleanup must retain the expired order's execution fee at ProtocolFee")
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("Cleanup refunds the unused principal and retains the earlier execution fee")
	h.Detail("Owner net BAR", bar.BalanceOf(aliceAddr)-aliceBarBefore)

	postCleanupAliceFoo := foo.BalanceOf(aliceAddr)
	postCleanupInputEscrow := foo.BalanceOf(lo.Address())
	postCleanupProtocolFee := bar.BalanceOf(protocolFeeAddr)

	testing.SetRealm(testing.NewUserRealm(cleanerAddr))

	duplicateCount, duplicateCursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(0, duplicateCount)
	h.Eq(uint64(0), duplicateCursor)
	h.Eq(postCleanupAliceFoo, foo.BalanceOf(aliceAddr))
	h.Eq(postCleanupInputEscrow, foo.BalanceOf(lo.Address()))
	h.Eq(postCleanupProtocolFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("Repeated cleanup leaves the refunded balance and custody unchanged")
	h.Detail("Owner FOO delta", foo.BalanceOf(aliceAddr)-aliceFooBefore)
	println()
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. Alice creates a 1000 FOO order and the keeper partially fills 400 before expiry
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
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
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     ProtocolFee BAR delta: 1
//
// [SCENARIO] 2. Expiry rejects another fill without changing the partial fill, fee, custody, or indexes
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-012]"
// [INFO] Expired fill rejection leaves the partial settlement unchanged
//     Order indexes: 1
//     order   : #1 by Alice, FOO -> BAR, EXPIRED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Cleanup refunds the remaining 600 FOO once and deletes both order indexes
// [INFO] CleanupExpiredOrders by cleaner
//     input   : after order #0, requested 10 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Cleanup refunds the unused principal and retains the earlier execution fee
//     Owner net BAR: 397
// [INFO] CleanupExpiredOrders by cleaner
//     input   : after order #0, requested 10 orders
//     result  : 0 orders refunded, next cursor 0
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Repeated cleanup leaves the refunded balance and custody unchanged
//     Owner FOO delta: -400
//
// [SCENARIO] done
