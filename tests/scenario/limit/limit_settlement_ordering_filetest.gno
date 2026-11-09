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

var (
	orderID                   uint64
	cleanupOrderID            uint64
	ownerFooStart             int64
	ownerBarStart             int64
	protocolFeeBarStart       int64
	inputEscrowStart          int64
	outputEscrowStart         int64
	routeArr                  string
	firstOutput               int64
	firstFee                  int64
	cumulativeGross           int64
	cumulativeFee             int64
	protocolFeeAfterCancel    int64
	ownerAllowanceBeforeStale int64

	ownerBeforeCleanup         int64
	inputEscrowBeforeCleanup   int64
	outputEscrowBeforeCleanup  int64
	feeBalanceBeforeCleanup    int64
	ownerAllowanceAfterCleanup int64
)

func main(cur realm) {
	setupSettlementOrdering(cur)
	scenarioFirstKeeperFill(cur)
	scenarioRejectStaleQuantity(cur)
	scenarioKeeperBValidRetry(cur)
	scenarioOwnerCancellation(cur)
	scenarioRejectCancelledOrderExecution(cur)
	scenarioOwnerCancelsExpiredOrder(cur)
	scenarioCleanupExpiredOrder(cur)
	scenarioRejectPostCleanupRetries(cur)
	println("[SCENARIO] done")
}

func setupSettlementOrdering(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(ownerAddr, "owner")
	h.RegisterName(keeperAAddr, "keeper A")
	h.RegisterName(keeperBAddr, "keeper B")
	h.RegisterName(protocolFeeAddr, "ProtocolFee")
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	router.SetSwapFee(cross(cur), 0)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Fund(0, cur, fooPath, ownerAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, ownerAddr, 5_000_000_000)
	testing.SetRealm(ownerRealm)
	h.Mint(0, cur, fee500, "1000000")

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAAddr)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperBAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.PrintConfig()
}

func scenarioFirstKeeperFill(cur realm) {
	println("[SCENARIO] 1. Keeper A partially fills the owner's order and forwards the measured fee")
	testing.SetRealm(ownerRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	ownerFooStart = foo.BalanceOf(ownerAddr)
	ownerBarStart = bar.BalanceOf(ownerAddr)
	protocolFeeBarStart = bar.BalanceOf(protocolFeeAddr)
	inputEscrowStart = foo.BalanceOf(lo.Address())
	outputEscrowStart = bar.BalanceOf(lo.Address())
	orderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)
	h.PrincipalEscrow(ownerFooStart, foo.BalanceOf(ownerAddr), inputEscrowStart, foo.BalanceOf(lo.Address()), 1000, 1000)

	routeArr = fooPath + ":" + barPath + ":500"

	testing.SetRealm(keeperARealm)

	firstInput, output := h.Execute(0, cur, orderID, 400, routeArr, "0")
	firstOutput = output

	h.Eq(int64(400), firstInput)

	firstFee = h.FeeFor(firstOutput, lo.GetOrder(orderID).ExecutionFeeRate())
	firstOrder := lo.GetOrder(orderID)
	h.Eq(int64(400), firstOrder.FilledInput())
	h.Eq(int64(600), firstOrder.RemainingInput())
	h.Eq(firstOutput, firstOrder.GrossOutput())
	h.Eq(firstFee, firstOrder.ExecutionFee())
	h.Eq(plimit.OrderStatusPartiallyFilled, firstOrder.Status(time.Now().Unix()))
	h.Eq(ownerBarStart+firstOutput-firstFee, bar.BalanceOf(ownerAddr))
	h.PrincipalEscrow(ownerFooStart, foo.BalanceOf(ownerAddr), inputEscrowStart, foo.BalanceOf(lo.Address()), 1000, 600)
	h.Eq(outputEscrowStart, bar.BalanceOf(lo.Address()))

	h.Ok(firstFee > 0, "the first Limit execution fee must be nonzero")
	h.Eq(protocolFeeBarStart+firstFee, bar.BalanceOf(protocolFeeAddr))

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart)
	println()
}

func scenarioRejectStaleQuantity(cur realm) {
	println("[SCENARIO] 2. Keeper B's stale 1000-input request is rejected without state changes")
	testing.SetRealm(keeperBRealm)

	ownerFooBeforeStale := foo.BalanceOf(ownerAddr)
	ownerBarBeforeStale := bar.BalanceOf(ownerAddr)
	keeperBFooBeforeStale := foo.BalanceOf(keeperBAddr)
	keeperBBarBeforeStale := bar.BalanceOf(keeperBAddr)
	protocolFeeBeforeStale := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBeforeStale := foo.BalanceOf(lo.Address())
	outputEscrowBeforeStale := bar.BalanceOf(lo.Address())
	ownerAllowanceBeforeStale = foo.Allowance(ownerAddr, lo.Address())
	inputRouterAllowanceBeforeStale := foo.Allowance(lo.Address(), routerAddr)
	outputRouterAllowanceBeforeStale := bar.Allowance(lo.Address(), routerAddr)
	protocolFeeAllowanceBeforeStale := bar.Allowance(lo.Address(), protocolFeeAddr)
	pendingFeeBeforeStale := lo.GetPendingExecutionFeeAmount(barPath)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 1000, routeArr, "0")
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
	h.Info("The stale request is rejected before Router or token side effects")
	h.PrintOrder(orderID)
	h.PrintEscrow()
	println()
}

func scenarioKeeperBValidRetry(cur realm) {
	println("[SCENARIO] 3. Keeper B retries with the current quantity")
	testing.SetRealm(keeperBRealm)

	secondInput, secondOutput := h.Execute(0, cur, orderID, 200, routeArr, "0")
	h.Eq(int64(200), secondInput)

	cumulativeGross = firstOutput + secondOutput
	secondOrder := lo.GetOrder(orderID)
	feeDelta := h.FeeFor(cumulativeGross, secondOrder.ExecutionFeeRate()) - firstFee
	cumulativeFee = firstFee + feeDelta

	h.Eq(int64(600), secondOrder.FilledInput())
	h.Eq(int64(400), secondOrder.RemainingInput())
	h.Eq(cumulativeGross, secondOrder.GrossOutput())
	h.Eq(cumulativeFee, secondOrder.ExecutionFee())
	h.Eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	h.PrincipalEscrow(ownerFooStart, foo.BalanceOf(ownerAddr), inputEscrowStart, foo.BalanceOf(lo.Address()), 1000, 400)
	h.Eq(outputEscrowStart, bar.BalanceOf(lo.Address()))

	h.Ok(feeDelta > 0, "the retry must accrue its cumulative Limit execution fee delta")
	h.Eq(protocolFeeBarStart+cumulativeFee, bar.BalanceOf(protocolFeeAddr))

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	println()
}

func scenarioOwnerCancellation(cur realm) {
	println("[SCENARIO] 4. Owner cancels the partially filled order")
	testing.SetRealm(ownerRealm)

	settlementSnapshot := *lo.GetOrder(orderID)
	protocolFeeBeforeCancel := bar.BalanceOf(protocolFeeAddr)
	cancelRefund := h.Cancel(0, cur, orderID)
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

	protocolFeeAfterCancel = bar.BalanceOf(protocolFeeAddr)

	println()
}

func scenarioRejectCancelledOrderExecution(cur realm) {
	println("[SCENARIO] 5. A cancelled order cannot execute again or pay twice")
	testing.SetRealm(keeperBRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 400, routeArr, "0")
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
	h.Info("A cancelled order cannot settle or forward its fee twice")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart)
	h.PrintOrder(orderID)
	h.PrintEscrow()
	println()
}

func scenarioOwnerCancelsExpiredOrder(cur realm) {
	println("[SCENARIO] 6. Owner cancellation of an expired order prevents a later cleanup refund")
	testing.SetRealm(ownerRealm)

	ownerBeforeExpiredCancel := foo.BalanceOf(ownerAddr)
	ownerBarBeforeExpiredCancel := bar.BalanceOf(ownerAddr)
	outputEscrowBeforeExpiredCancel := bar.BalanceOf(lo.Address())
	protocolFeeBeforeExpiredCancel := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBeforeExpiredCancel := foo.BalanceOf(lo.Address())
	expiredCancelID := h.Create(0, cur, fooPath, barPath, 500, 450, 0, time.Now().Unix()+300)
	ownerAllowanceAfterExpiredCreate := foo.Allowance(ownerAddr, lo.Address())

	expiredCancelSnapshot := *lo.GetOrder(expiredCancelID)
	h.Eq(plimit.OrderStatusOpen, expiredCancelSnapshot.Status(time.Now().Unix()))
	testing.SkipHeights(61)
	h.Eq(plimit.OrderStatusExpired, expiredCancelSnapshot.Status(time.Now().Unix()))
	h.PrintOrder(expiredCancelID)
	h.PrintEscrow()

	expiredOwnerRefund := h.Cancel(0, cur, expiredCancelID)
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

	cleanupAfterCancel, cleanupAfterCancelCursor := h.Cleanup(0, cur, 0, 10)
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
	h.Info("Cleanup cannot refund the already-cancelled expired order")
	println()
}

func scenarioCleanupExpiredOrder(cur realm) {
	println("[SCENARIO] 7. Public cleanup refunds an expired order")
	testing.SetRealm(ownerRealm)

	ownerBeforeCleanup = foo.BalanceOf(ownerAddr)
	inputEscrowBeforeCleanup = foo.BalanceOf(lo.Address())
	outputEscrowBeforeCleanup = bar.BalanceOf(lo.Address())
	feeBalanceBeforeCleanup = bar.BalanceOf(protocolFeeAddr)
	cleanupOrderID = h.Create(0, cur, fooPath, barPath, 700, 630, 0, time.Now().Unix()+300)
	cleanupOrderSnapshot := *lo.GetOrder(cleanupOrderID)
	h.Eq(plimit.OrderStatusOpen, cleanupOrderSnapshot.Status(time.Now().Unix()))

	ownerAllowanceAfterCleanup = foo.Allowance(ownerAddr, lo.Address())

	testing.SkipHeights(61)
	h.Eq(plimit.OrderStatusExpired, cleanupOrderSnapshot.Status(time.Now().Unix()))
	h.PrintOrder(cleanupOrderID)
	h.PrintEscrow()
	testing.SetRealm(keeperARealm)

	cleanupRefunds, cleanupCursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(1, cleanupRefunds)
	h.Eq(uint64(0), cleanupCursor)
	h.Eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	h.Eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(ownerAllowanceAfterCleanup, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(true, lo.GetOrder(cleanupOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(cleanupOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, cleanupOrderID)))
	h.Eq(int64(700), cleanupOrderSnapshot.RemainingInput())
	h.Eq(int64(0), cleanupOrderSnapshot.RefundedInput())
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	println()
}

func scenarioRejectPostCleanupRetries(cur realm) {
	println("[SCENARIO] 8. Post-cleanup cancellation and execution are rejected without duplicate settlement")
	testing.SetRealm(ownerRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), cleanupOrderID)
	})
	h.Eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	h.Eq(ownerAllowanceAfterCleanup, foo.Allowance(ownerAddr, lo.Address()))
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
		lo.ExecuteOrderSingle(cross(cur), cleanupOrderID, 700, routeArr, "0")
	})
	h.Eq(true, lo.GetOrder(cleanupOrderID) == nil)
	h.Eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	h.Eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	h.Eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(ownerAllowanceAfterCleanup, foo.Allowance(ownerAddr, lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("Post-cleanup retries cannot refund or settle the removed order")
	h.Detail("Owner net BAR", bar.BalanceOf(ownerAddr)-ownerBarStart)
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart)
	h.Detail("Order indexes", lo.GetOrders().Size())
	h.PrintOrder(cleanupOrderID)
	h.PrintEscrow()
	println()
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. Keeper A partially fills the owner's order and forwards the measured fee
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #1 by keeper A
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     ProtocolFee BAR delta: 1
//
// [SCENARIO] 2. Keeper B's stale 1000-input request is rejected without state changes
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-014]"
// [INFO] The stale request is rejected before Router or token side effects
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Keeper B retries with the current quantity
// [INFO] ExecuteOrderSingle #1 by keeper B
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to owner, input refund 0 FOO
//     total   : filled 600 FOO, pool output 596 BAR, execution fee 2 BAR, remaining 400 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 600 FOO, refunded 0 FOO, remaining 400 FOO
//     output  : gross 596 BAR, execution fee 2 BAR, owner net 594 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 400 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. Owner cancels the partially filled order
// [INFO] CancelOrder #1 by owner
//     refund  : 400 FOO
//     settled : previously filled 600 FOO, gross 596 BAR, execution fee 2 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 5. A cancelled order cannot execute again or pay twice
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] A cancelled order cannot settle or forward its fee twice
//     ProtocolFee BAR delta: 2
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 6. Owner cancellation of an expired order prevents a later cleanup refund
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 500 FOO, minimum output 450 BAR
//     debited : 500 FOO from owner
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 500 FOO for 450 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 500 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     order   : #2 by owner, FOO -> BAR, EXPIRED
//     terms   : 500 FOO for 450 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 500 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #2 by owner
//     refund  : 500 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CleanupExpiredOrders by keeper B
//     input   : after order #0, requested 10 orders
//     result  : 0 orders refunded, next cursor 0
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Cleanup cannot refund the already-cancelled expired order
//
// [SCENARIO] 7. Public cleanup refunds an expired order
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 700 FOO, minimum output 630 BAR
//     debited : 700 FOO from owner
//     order   : #3 by owner, FOO -> BAR, OPEN
//     terms   : 700 FOO for 630 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568495
//     settled : filled 0 FOO, refunded 0 FOO, remaining 700 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 700 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     order   : #3 by owner, FOO -> BAR, EXPIRED
//     terms   : 700 FOO for 630 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568495
//     settled : filled 0 FOO, refunded 0 FOO, remaining 700 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 700 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CleanupExpiredOrders by keeper A
//     input   : after order #0, requested 10 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 8. Post-cleanup cancellation and execution are rejected without duplicate settlement
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] Post-cleanup retries cannot refund or settle the removed order
//     Owner net BAR: 594
//     ProtocolFee BAR delta: 2
//     Order indexes: 0
//     order   : #3 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
