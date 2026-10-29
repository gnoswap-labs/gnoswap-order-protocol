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
	h.PrintConfig()
	println("[SCENARIO] 1. Keeper A partially fills the owner's order and forwards the measured fee")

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
	h.PrintOrder(orderID)
	h.PrintEscrow()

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
	h.Info("keeper A first fill", "id", orderID, "input", firstInput, "grossOutput", firstOutput,
		"fee", firstFee, "ownerNet", bar.BalanceOf(ownerAddr)-ownerBarStart,
		"remaining", firstOrder.RemainingInput(), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 2. Keeper B's stale 1000-input request is rejected without state changes")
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
	h.Info("stale quantity rejected", "id", orderID, "requestedInput", int64(1000),
		"filled", staleOrder.FilledInput(), "remaining", staleOrder.RemainingInput(),
		"grossOutput", staleOrder.GrossOutput(), "fee", staleOrder.ExecutionFee(),
		"FOOEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowStart,
		"BAREscrowDelta", bar.BalanceOf(lo.Address())-outputEscrowStart,
		"pendingFeeBAR", lo.GetPendingExecutionFeeAmount(barPath),
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 3. Keeper B retries with the current quantity and the owner cancels the remaining principal")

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
	h.Info("keeper B valid retry", "id", orderID, "input", secondInput, "grossOutput", secondOutput,
		"incrementalFee", secondFee, "cumulativeGross", cumulativeGross, "cumulativeFee", cumulativeFee,
		"ownerNet", bar.BalanceOf(ownerAddr)-ownerBarStart, "remaining", secondOrder.RemainingInput())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 4. Owner cancellation removes the order after its partial fills")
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
	h.Info("owner cancelled remainder", "id", orderID, "refund", cancelRefund,
		"filled", settlementSnapshot.FilledInput(), "cumulativeGross", cumulativeGross,
		"cumulativeFee", cumulativeFee, "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size(), "inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowStart)
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 5. A cancelled order cannot execute again or pay twice")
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
	h.Info("cancelled-order execution rejected", "id", orderID,
		"ownerNet", bar.BalanceOf(ownerAddr)-ownerBarStart,
		"protocolFeeDelta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 6. Owner cancellation of an expired order prevents a later cleanup refund")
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

	h.PrintOrder(expiredCancelID)
	expiredCancelSnapshot := *lo.GetOrder(expiredCancelID)
	h.Eq(plimit.OrderStatusOpen, expiredCancelSnapshot.Status(time.Now().Unix()))
	testing.SkipHeights(61)
	h.Eq(plimit.OrderStatusExpired, expiredCancelSnapshot.Status(time.Now().Unix()))
	h.PrintOrder(expiredCancelID)
	h.PrintEscrow()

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
	h.Info("expired owner cancellation before cleanup", "id", expiredCancelID, "refund", expiredOwnerRefund,
		"laterCleanupRefunds", cleanupAfterCancel, "ownerInputDelta", foo.BalanceOf(ownerAddr)-ownerBeforeExpiredCancel,
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBeforeExpiredCancel,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(expiredCancelID)
	h.PrintEscrow()

	println("[SCENARIO] 7. Cleanup refunds an expired order before any owner or keeper can settle it")
	// Create this expired order only after the prior order has been removed;
	// cleanup's first scan cannot refund an unrelated expired record.
	testing.SetRealm(ownerRealm)

	ownerBeforeCleanup := foo.BalanceOf(ownerAddr)
	inputEscrowBeforeCleanup := foo.BalanceOf(lo.Address())
	outputEscrowBeforeCleanup := bar.BalanceOf(lo.Address())
	feeBalanceBeforeCleanup := bar.BalanceOf(protocolFeeAddr)
	cleanupOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 700, 630, 0, time.Now().Unix()+300)
	cleanupOrderSnapshot := *lo.GetOrder(cleanupOrderID)
	h.PrintOrder(cleanupOrderID)
	h.Eq(plimit.OrderStatusOpen, cleanupOrderSnapshot.Status(time.Now().Unix()))

	ownerAllowanceAfterCleanupCreate := foo.Allowance(ownerAddr, lo.Address())

	testing.SkipHeights(61)
	h.Eq(plimit.OrderStatusExpired, cleanupOrderSnapshot.Status(time.Now().Unix()))
	h.PrintOrder(cleanupOrderID)
	h.PrintEscrow()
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
	h.Info("cleanup before owner cancellation", "id", cleanupOrderID, "ordersRefunded", cleanupRefunds,
		"cursor", cleanupCursor, "ownerInputDelta", foo.BalanceOf(ownerAddr)-ownerBeforeCleanup,
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBeforeCleanup,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(cleanupOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 8. Post-cleanup cancellation and execution are rejected without duplicate settlement")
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
	h.Info("post-cleanup settlement retries rejected", "id", cleanupOrderID,
		"ownerInput", foo.BalanceOf(ownerAddr), "ownerOutput", bar.BalanceOf(ownerAddr),
		"protocolFeeDelta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart,
		"FOOEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowStart,
		"BAREscrowDelta", bar.BalanceOf(lo.Address())-outputEscrowStart,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(cleanupOrderID)
	h.PrintEscrow()
	h.Info("settlement final state", "ownerNetOutput", bar.BalanceOf(ownerAddr)-ownerBarStart,
		"feesCollected", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart,
		"pendingFeeBAR", lo.GetPendingExecutionFeeAmount(barPath),
		"FOOEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowStart,
		"BAREscrowDelta", bar.BalanceOf(lo.Address())-outputEscrowStart,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
}

// Output:
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. Keeper A partially fills the owner's order and forwards the measured fee
// [INFO] order id=1 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] keeper A first fill id=1 input=400 grossOutput=398 fee=1 ownerNet=397 remaining=600 globalIndex=1 ownerIndex=1
// [INFO] order id=1 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Keeper B's stale 1000-input request is rejected without state changes
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-014]"
// [INFO] stale quantity rejected id=1 requestedInput=1000 filled=400 remaining=600 grossOutput=398 fee=1 FOOEscrowDelta=600 BAREscrowDelta=0 pendingFeeBAR=0 globalIndex=1 ownerIndex=1
// [INFO] order id=1 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Keeper B retries with the current quantity and the owner cancels the remaining principal
// [INFO] keeper B valid retry id=1 input=200 grossOutput=198 incrementalFee=1 cumulativeGross=596 cumulativeFee=2 ownerNet=594 remaining=400
// [INFO] order id=1 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=600 refunded=0 remaining=400 gross=596 executionFee=2 ownerNet=594 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=400 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. Owner cancellation removes the order after its partial fills
// [INFO] owner cancelled remainder id=1 refund=400 filled=600 cumulativeGross=596 cumulativeFee=2 globalIndex=0 ownerIndex=0 inputEscrowDelta=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 5. A cancelled order cannot execute again or pay twice
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] cancelled-order execution rejected id=1 ownerNet=594 protocolFeeDelta=2 globalIndex=0 ownerIndex=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 6. Owner cancellation of an expired order prevents a later cleanup refund
// [INFO] order id=2 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=OPEN making=500 taking=450 slippageBps=0 executionFeeRate=50 expiresAt=1234568190 filled=0 refunded=0 remaining=500 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] order id=2 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=EXPIRED making=500 taking=450 slippageBps=0 executionFeeRate=50 expiresAt=1234568190 filled=0 refunded=0 remaining=500 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=500 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] expired owner cancellation before cleanup id=2 refund=500 laterCleanupRefunds=0 ownerInputDelta=0 inputEscrowDelta=0 globalIndex=0 ownerIndex=0
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 7. Cleanup refunds an expired order before any owner or keeper can settle it
// [INFO] order id=3 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=OPEN making=700 taking=630 slippageBps=0 executionFeeRate=50 expiresAt=1234568495 filled=0 refunded=0 remaining=700 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] order id=3 owner=g1wdjhgarvv5kk7amwv4e97h6lta047h6l5p4gxv pair=FOO>BAR status=EXPIRED making=700 taking=630 slippageBps=0 executionFeeRate=50 expiresAt=1234568495 filled=0 refunded=0 remaining=700 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=700 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] cleanup before owner cancellation id=3 ordersRefunded=1 cursor=0 ownerInputDelta=0 inputEscrowDelta=0 globalIndex=0 ownerIndex=0
// [INFO] order id=3 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 8. Post-cleanup cancellation and execution are rejected without duplicate settlement
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-010]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] post-cleanup settlement retries rejected id=3 ownerInput=4998999400 ownerOutput=4999000594 protocolFeeDelta=2 FOOEscrowDelta=0 BAREscrowDelta=0 globalIndex=0 ownerIndex=0
// [INFO] order id=3 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] settlement final state ownerNetOutput=594 feesCollected=2 pendingFeeBAR=0 FOOEscrowDelta=0 BAREscrowDelta=0 globalIndex=0 ownerIndex=0
