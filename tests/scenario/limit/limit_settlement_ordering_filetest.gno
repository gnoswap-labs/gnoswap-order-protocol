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
	routerAddr, _   = access.GetAddress(prbac.ROLE_ROUTER.String())
	ownerAddr       = testutils.TestAddress("settle-owner")
	ownerRealm      = testing.NewUserRealm(ownerAddr)
	keeperAAddr     = testutils.TestAddress("settle-keeper-a")
	keeperARealm    = testing.NewUserRealm(keeperAAddr)
	keeperBAddr     = testutils.TestAddress("settle-keeper-b")
	keeperBRealm    = testing.NewUserRealm(keeperBAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, ownerAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, ownerAddr, 5_000_000_000)
	testing.SetRealm(ownerRealm)
	h.Mint(0, cur, fee500, "1000000")

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAAddr)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperBAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)
	println("[SCENARIO] Limit settlement ordering rejects stale keeper quantity and prevents duplicate refunds or payouts")

	testing.SetRealm(ownerRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	ownerFooStart := foo.BalanceOf(ownerAddr)
	ownerBarStart := bar.BalanceOf(ownerAddr)
	protocolFeeBarStart := bar.BalanceOf(protocolFeeAddr)
	inputEscrowStart := foo.BalanceOf(lo.Address())
	outputEscrowStart := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)
	h.PrincipalEscrow(ownerFooStart, foo.BalanceOf(ownerAddr), inputEscrowStart, foo.BalanceOf(lo.Address()), 1000, 1000)

	routeArr := fooPath + ":" + barPath + ":500"

	testing.SetRealm(keeperARealm)

	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	h.Eq(int64(400), firstInput)

	firstFee := h.FeeFor(firstOutput, lo.GetOrder(orderID).ExecutionFeeRate())
	firstOrder := lo.GetOrder(orderID)
	h.Eq(int64(400), firstOrder.FilledInput())
	h.Eq(int64(600), firstOrder.RemainingInput())
	h.Eq(firstOutput, firstOrder.GrossOutput())
	h.Eq(firstFee, firstOrder.ExecutionFee())
	h.Eq(plimit.OrderStatusPartiallyFilled, firstOrder.Status(time.Now().Unix()))
	h.Eq(ownerBarStart+firstOutput-firstFee, bar.BalanceOf(ownerAddr))
	h.PrincipalEscrow(ownerFooStart, foo.BalanceOf(ownerAddr), inputEscrowStart, foo.BalanceOf(lo.Address()), 1000, 600)
	h.Eq(outputEscrowStart, bar.BalanceOf(lo.Address()))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarStart+firstFee {
		panic("protocol_fee must receive the first Limit execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	println("[INFO] keeperA first fill: input", firstInput, "gross", firstOutput, "fee", firstFee, "owner net", bar.BalanceOf(ownerAddr)-ownerBarStart, "remaining", firstOrder.RemainingInput(), "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	// Keeper B's 1000 request is stale after keeper A filled 400. The guard
	// rejects it before any Router, token, accounting, fee, or allowance effect.
	testing.SetRealm(keeperBRealm)

	ownerFooBeforeStale := foo.BalanceOf(ownerAddr)
	ownerBarBeforeStale := bar.BalanceOf(ownerAddr)
	keeperBFooBeforeStale := foo.BalanceOf(keeperBAddr)
	keeperBBarBeforeStale := bar.BalanceOf(keeperBAddr)
	protocolFeeBeforeStale := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBeforeStale := foo.BalanceOf(lo.Address())
	outputEscrowBeforeStale := bar.BalanceOf(lo.Address())
	ownerAllowanceBeforeStale := foo.Allowance(ownerAddr, lo.Address())
	inputRouterAllowanceBeforeStale := foo.Allowance(lo.Address(), routerAddr)
	outputRouterAllowanceBeforeStale := bar.Allowance(lo.Address(), routerAddr)
	protocolFeeAllowanceBeforeStale := bar.Allowance(lo.Address(), protocolFeeAddr)
	pendingFeeBeforeStale := lo.GetPendingExecutionFeeAmount(barPath)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 1000, routeArr, "100")
	})

	staleOrder := lo.GetOrder(orderID)
	h.Eq(int64(400), staleOrder.FilledInput())
	h.Eq(int64(600), staleOrder.RemainingInput())
	h.Eq(firstOutput, staleOrder.GrossOutput())
	h.Eq(firstFee, staleOrder.ExecutionFee())
	h.Eq(int64(0), staleOrder.RefundedInput())
	h.Eq(plimit.OrderStatusPartiallyFilled, staleOrder.Status(time.Now().Unix()))
	h.Eq(ownerFooBeforeStale, foo.BalanceOf(ownerAddr))
	h.Eq(ownerBarBeforeStale, bar.BalanceOf(ownerAddr))
	h.Eq(keeperBFooBeforeStale, foo.BalanceOf(keeperBAddr))
	h.Eq(keeperBBarBeforeStale, bar.BalanceOf(keeperBAddr))
	h.Eq(protocolFeeBeforeStale, bar.BalanceOf(protocolFeeAddr))
	h.Eq(inputEscrowBeforeStale, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBeforeStale, bar.BalanceOf(lo.Address()))
	h.Eq(ownerAllowanceBeforeStale, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(inputRouterAllowanceBeforeStale, foo.Allowance(lo.Address(), routerAddr))
	h.Eq(outputRouterAllowanceBeforeStale, bar.Allowance(lo.Address(), routerAddr))
	h.Eq(protocolFeeAllowanceBeforeStale, bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(pendingFeeBeforeStale, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
	h.Eq(1, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] keeperB stale 1000 rejected: filled", staleOrder.FilledInput(), "remaining", staleOrder.RemainingInput(), "gross", staleOrder.GrossOutput(), "execution fee", staleOrder.ExecutionFee(), "input/output escrow", foo.BalanceOf(lo.Address())-inputEscrowStart, bar.BalanceOf(lo.Address())-outputEscrowStart, "fee pending", lo.GetPendingExecutionFeeAmount(barPath), "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 200, routeArr, "100")
	h.Eq(int64(200), secondInput)

	cumulativeGross := firstOutput + secondOutput
	secondOrder := lo.GetOrder(orderID)
	cumulativeFee := h.FeeFor(cumulativeGross, secondOrder.ExecutionFeeRate())
	secondFee := cumulativeFee - firstFee

	h.Eq(int64(600), secondOrder.FilledInput())
	h.Eq(int64(400), secondOrder.RemainingInput())
	h.Eq(cumulativeGross, secondOrder.GrossOutput())
	h.Eq(cumulativeFee, secondOrder.ExecutionFee())
	h.Eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	h.PrincipalEscrow(ownerFooStart, foo.BalanceOf(ownerAddr), inputEscrowStart, foo.BalanceOf(lo.Address()), 1000, 400)
	h.Eq(outputEscrowStart, bar.BalanceOf(lo.Address()))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarStart+cumulativeFee {
		panic("protocol_fee must receive both authorized Limit execution fees")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	println("[INFO] keeperB valid retry: input", secondInput, "gross", secondOutput, "incremental fee", secondFee, "cumulative gross/fee", cumulativeGross, cumulativeFee, "owner net", bar.BalanceOf(ownerAddr)-ownerBarStart, "remaining", secondOrder.RemainingInput())

	testing.SetRealm(ownerRealm)

	settlementSnapshot := *lo.GetOrder(orderID)
	protocolFeeBeforeCancel := bar.BalanceOf(protocolFeeAddr)
	cancelRefund := lo.CancelOrder(cross(cur), orderID)
	h.Eq(int64(400), cancelRefund)
	h.Eq(ownerFooStart-600, foo.BalanceOf(ownerAddr))
	h.Eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	h.Eq(inputEscrowStart, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowStart, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeBeforeCancel, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(int64(600), settlementSnapshot.FilledInput())
	h.Eq(int64(400), settlementSnapshot.RemainingInput())
	h.Eq(cumulativeGross, settlementSnapshot.GrossOutput())
	h.Eq(cumulativeFee, settlementSnapshot.ExecutionFee())

	protocolFeeAfterCancel := bar.BalanceOf(protocolFeeAddr)
	println("[INFO] owner canceled remainder: refund", cancelRefund, "filled", settlementSnapshot.FilledInput(), "gross/fee", cumulativeGross, cumulativeFee, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowStart)

	testing.SetRealm(keeperBRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	})
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(ownerFooStart-600, foo.BalanceOf(ownerAddr))
	h.Eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	h.Eq(protocolFeeAfterCancel, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(inputEscrowStart, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowStart, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(ownerAllowanceBeforeStale, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] stale execution after cancellation: order absent, owner net", bar.BalanceOf(ownerAddr)-ownerBarStart, "protocol fee delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	// Cancel an expired order as its owner first. A later cleanup sees no live
	// record and therefore cannot issue the same refund again.
	testing.SetRealm(ownerRealm)

	ownerBeforeExpiredCancel := foo.BalanceOf(ownerAddr)
	ownerBarBeforeExpiredCancel := bar.BalanceOf(ownerAddr)
	outputEscrowBeforeExpiredCancel := bar.BalanceOf(lo.Address())
	protocolFeeBeforeExpiredCancel := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBeforeExpiredCancel := foo.BalanceOf(lo.Address())
	expiredCancelID := lo.CreateOrder(cross(cur), fooPath, barPath, 500, 450, 0, time.Now().Unix()+300)
	ownerAllowanceAfterExpiredCreate := foo.Allowance(ownerAddr, lo.Address())
	expiredCancelSnapshot := *lo.GetOrder(expiredCancelID)
	h.Eq(plimit.OrderStatusOpen, expiredCancelSnapshot.Status(time.Now().Unix()))
	testing.SkipHeights(61)
	h.Eq(plimit.OrderStatusExpired, expiredCancelSnapshot.Status(time.Now().Unix()))

	expiredOwnerRefund := lo.CancelOrder(cross(cur), expiredCancelID)
	h.Eq(int64(500), expiredOwnerRefund)
	h.Eq(ownerBeforeExpiredCancel, foo.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeExpiredCancel, foo.BalanceOf(lo.Address()))
	h.Eq(ownerBarBeforeExpiredCancel, bar.BalanceOf(ownerAddr))
	h.Eq(outputEscrowBeforeExpiredCancel, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeBeforeExpiredCancel, bar.BalanceOf(protocolFeeAddr))
	h.Eq(ownerAllowanceAfterExpiredCreate, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(true, lo.GetOrder(expiredCancelID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(expiredCancelID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, expiredCancelID)))
	testing.SetRealm(keeperBRealm)

	cleanupAfterCancel, cleanupAfterCancelCursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(0, cleanupAfterCancel)
	h.Eq(uint64(0), cleanupAfterCancelCursor)
	h.Eq(ownerBeforeExpiredCancel, foo.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeExpiredCancel, foo.BalanceOf(lo.Address()))
	h.Eq(ownerBarBeforeExpiredCancel, bar.BalanceOf(ownerAddr))
	h.Eq(outputEscrowBeforeExpiredCancel, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeBeforeExpiredCancel, bar.BalanceOf(protocolFeeAddr))
	h.Eq(ownerAllowanceAfterExpiredCreate, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	println("[INFO] expired owner cancellation before cleanup: refund", expiredOwnerRefund, "later cleanup", cleanupAfterCancel, "owner input delta", foo.BalanceOf(ownerAddr)-ownerBeforeExpiredCancel, "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBeforeExpiredCancel, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	// Create this expired order only after the prior order has been removed;
	// cleanup's first scan cannot refund an unrelated expired record.
	testing.SetRealm(ownerRealm)

	ownerBeforeCleanup := foo.BalanceOf(ownerAddr)
	inputEscrowBeforeCleanup := foo.BalanceOf(lo.Address())
	outputEscrowBeforeCleanup := bar.BalanceOf(lo.Address())
	feeBalanceBeforeCleanup := bar.BalanceOf(protocolFeeAddr)
	cleanupOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 700, 630, 0, time.Now().Unix()+300)
	cleanupOrderSnapshot := *lo.GetOrder(cleanupOrderID)
	h.Eq(plimit.OrderStatusOpen, cleanupOrderSnapshot.Status(time.Now().Unix()))

	ownerAllowanceAfterCleanupCreate := foo.Allowance(ownerAddr, lo.Address())

	testing.SkipHeights(61)
	h.Eq(plimit.OrderStatusExpired, cleanupOrderSnapshot.Status(time.Now().Unix()))
	testing.SetRealm(keeperARealm)

	cleanupRefunds, cleanupCursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(1, cleanupRefunds)
	h.Eq(uint64(0), cleanupCursor)
	h.Eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	h.Eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(ownerAllowanceAfterCleanupCreate, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(true, lo.GetOrder(cleanupOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(cleanupOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, cleanupOrderID)))
	h.Eq(int64(700), cleanupOrderSnapshot.RemainingInput())
	h.Eq(int64(0), cleanupOrderSnapshot.RefundedInput())
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	println("[INFO] cleanup before owner cancellation: refunded orders", cleanupRefunds, "cursor", cleanupCursor, "owner input delta", foo.BalanceOf(ownerAddr)-ownerBeforeCleanup, "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBeforeCleanup, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	testing.SetRealm(ownerRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), cleanupOrderID)
	})
	h.Eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	h.Eq(ownerAllowanceAfterCleanupCreate, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	h.Eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	h.Eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(0, lo.GetOrdersByOwner().Size())

	testing.SetRealm(keeperARealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), cleanupOrderID, 700, routeArr, "100")
	})
	h.Eq(true, lo.GetOrder(cleanupOrderID) == nil)
	h.Eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	h.Eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	h.Eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(ownerAllowanceAfterCleanupCreate, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] post-cleanup cancel/execute both notfound: owner input", foo.BalanceOf(ownerAddr), "owner output", bar.BalanceOf(ownerAddr), "ProtocolFee delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart, "input/output escrow delta", foo.BalanceOf(lo.Address())-inputEscrowStart, bar.BalanceOf(lo.Address())-outputEscrowStart, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
	println("[RESULT] final owner net output", bar.BalanceOf(ownerAddr)-ownerBarStart, "fees collected", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart, "pending execution fee", lo.GetPendingExecutionFeeAmount(barPath), "input/output escrow delta", foo.BalanceOf(lo.Address())-inputEscrowStart, bar.BalanceOf(lo.Address())-outputEscrowStart, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

// Output:
// [SCENARIO] Limit settlement ordering rejects stale keeper quantity and prevents duplicate refunds or payouts
// [INFO] keeperA first fill: input 400 gross 398 fee 1 owner net 397 remaining 600 indexes 1 1
// [EXPECTED] keeperB stale 1000 rejected: filled 400 remaining 600 gross 398 execution fee 1 input/output escrow 600 0 fee pending 0 indexes 1 1
// [INFO] keeperB valid retry: input 200 gross 198 incremental fee 1 cumulative gross/fee 596 2 owner net 594 remaining 400
// [INFO] owner canceled remainder: refund 400 filled 600 gross/fee 596 2 indexes 0 0 input escrow delta 0
// [EXPECTED] stale execution after cancellation: order absent, owner net 594 protocol fee delta 2 indexes 0 0
// [INFO] expired owner cancellation before cleanup: refund 500 later cleanup 0 owner input delta 0 input escrow delta 0 indexes 0 0
// [INFO] cleanup before owner cancellation: refunded orders 1 cursor 0 owner input delta 0 input escrow delta 0 indexes 0 0
// [EXPECTED] post-cleanup cancel/execute both notfound: owner input 4998999400 owner output 4999000594 ProtocolFee delta 2 input/output escrow delta 0 0 indexes 0 0
// [RESULT] final owner net output 594 fees collected 2 pending execution fee 0 input/output escrow delta 0 0 live indexes 0 0
