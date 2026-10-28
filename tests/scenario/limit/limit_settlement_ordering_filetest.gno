// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var t = &testing.T{}

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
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
	setupPoolAndLiquidity(cur)

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAAddr)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperBAddr)
	println("[SCENARIO] Limit settlement ordering rejects stale keeper quantity and prevents duplicate refunds or payouts")

	testing.SetRealm(ownerRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	ownerFooStart := foo.BalanceOf(ownerAddr)
	ownerBarStart := bar.BalanceOf(ownerAddr)
	protocolFeeBarStart := bar.BalanceOf(protocolFeeAddr)
	inputEscrowStart := foo.BalanceOf(lo.Address())
	outputEscrowStart := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	eq(uint64(1), orderID)
	eq(ownerFooStart-1000, foo.BalanceOf(ownerAddr))
	eq(inputEscrowStart+1000, foo.BalanceOf(lo.Address()))

	routeArr := fooPath + ":" + barPath + ":500"

	testing.SetRealm(keeperARealm)

	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	eq(int64(400), firstInput)

	firstFee := feeFor(firstOutput, 50)
	firstOrder := lo.GetOrder(orderID)
	eq(int64(400), firstOrder.FilledInput())
	eq(int64(600), firstOrder.RemainingInput())
	eq(firstOutput, firstOrder.GrossOutput())
	eq(firstFee, firstOrder.ExecutionFee())
	eq(plimit.OrderStatusPartiallyFilled, firstOrder.Status(time.Now().Unix()))
	eq(ownerFooStart-1000, foo.BalanceOf(ownerAddr))
	eq(ownerBarStart+firstOutput-firstFee, bar.BalanceOf(ownerAddr))
	eq(inputEscrowStart+600, foo.BalanceOf(lo.Address()))
	eq(outputEscrowStart, bar.BalanceOf(lo.Address()))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarStart+firstFee {
		panic("ProtocolFee must receive the first Limit execution fee")
	}

	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(1, lo.GetOrders().Size())
	eq(1, lo.GetOrdersByOwner().Size())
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
	pendingFeeBeforeStale := lo.GetPendingProtocolFeeAmount(barPath)

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 1000, routeArr, "100")
	})

	staleOrder := lo.GetOrder(orderID)
	eq(int64(400), staleOrder.FilledInput())
	eq(int64(600), staleOrder.RemainingInput())
	eq(firstOutput, staleOrder.GrossOutput())
	eq(firstFee, staleOrder.ExecutionFee())
	eq(int64(0), staleOrder.RefundedInput())
	eq(plimit.OrderStatusPartiallyFilled, staleOrder.Status(time.Now().Unix()))
	eq(ownerFooBeforeStale, foo.BalanceOf(ownerAddr))
	eq(ownerBarBeforeStale, bar.BalanceOf(ownerAddr))
	eq(keeperBFooBeforeStale, foo.BalanceOf(keeperBAddr))
	eq(keeperBBarBeforeStale, bar.BalanceOf(keeperBAddr))
	eq(protocolFeeBeforeStale, bar.BalanceOf(protocolFeeAddr))
	eq(inputEscrowBeforeStale, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBeforeStale, bar.BalanceOf(lo.Address()))
	eq(ownerAllowanceBeforeStale, foo.Allowance(ownerAddr, lo.Address()))
	eq(inputRouterAllowanceBeforeStale, foo.Allowance(lo.Address(), routerAddr))
	eq(outputRouterAllowanceBeforeStale, bar.Allowance(lo.Address(), routerAddr))
	eq(protocolFeeAllowanceBeforeStale, bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(pendingFeeBeforeStale, lo.GetPendingProtocolFeeAmount(barPath))
	eq(1, lo.GetOrders().Size())
	eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
	eq(1, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] keeperB stale 1000 rejected: filled", staleOrder.FilledInput(), "remaining", staleOrder.RemainingInput(), "gross", staleOrder.GrossOutput(), "fee", staleOrder.ExecutionFee(), "input/output escrow", foo.BalanceOf(lo.Address())-inputEscrowStart, bar.BalanceOf(lo.Address())-outputEscrowStart, "fee pending", lo.GetPendingProtocolFeeAmount(barPath), "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 200, routeArr, "100")
	eq(int64(200), secondInput)

	cumulativeGross := firstOutput + secondOutput
	cumulativeFee := feeFor(cumulativeGross, 50)
	secondFee := cumulativeFee - firstFee
	secondOrder := lo.GetOrder(orderID)
	eq(int64(600), secondOrder.FilledInput())
	eq(int64(400), secondOrder.RemainingInput())
	eq(cumulativeGross, secondOrder.GrossOutput())
	eq(cumulativeFee, secondOrder.ExecutionFee())
	eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	eq(ownerFooStart-1000, foo.BalanceOf(ownerAddr))
	eq(inputEscrowStart+400, foo.BalanceOf(lo.Address()))
	eq(outputEscrowStart, bar.BalanceOf(lo.Address()))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarStart+cumulativeFee {
		panic("ProtocolFee must receive both authorized Limit execution fees")
	}

	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	println("[INFO] keeperB valid retry: input", secondInput, "gross", secondOutput, "incremental fee", secondFee, "cumulative gross/fee", cumulativeGross, cumulativeFee, "owner net", bar.BalanceOf(ownerAddr)-ownerBarStart, "remaining", secondOrder.RemainingInput())

	testing.SetRealm(ownerRealm)

	settlementSnapshot := *lo.GetOrder(orderID)
	protocolFeeBeforeCancel := bar.BalanceOf(protocolFeeAddr)
	cancelRefund := lo.CancelOrder(cross(cur), orderID)
	eq(int64(400), cancelRefund)
	eq(ownerFooStart-600, foo.BalanceOf(ownerAddr))
	eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	eq(inputEscrowStart, foo.BalanceOf(lo.Address()))
	eq(outputEscrowStart, bar.BalanceOf(lo.Address()))
	eq(protocolFeeBeforeCancel, bar.BalanceOf(protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(true, lo.GetOrder(orderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
	eq(int64(600), settlementSnapshot.FilledInput())
	eq(int64(400), settlementSnapshot.RemainingInput())
	eq(cumulativeGross, settlementSnapshot.GrossOutput())
	eq(cumulativeFee, settlementSnapshot.ExecutionFee())

	protocolFeeAfterCancel := bar.BalanceOf(protocolFeeAddr)
	println("[INFO] owner canceled remainder: refund", cancelRefund, "filled", settlementSnapshot.FilledInput(), "gross/fee", cumulativeGross, cumulativeFee, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowStart)

	testing.SetRealm(keeperBRealm)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	})
	eq(true, lo.GetOrder(orderID) == nil)
	eq(ownerFooStart-600, foo.BalanceOf(ownerAddr))
	eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	eq(protocolFeeAfterCancel, bar.BalanceOf(protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(inputEscrowStart, foo.BalanceOf(lo.Address()))
	eq(outputEscrowStart, bar.BalanceOf(lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(ownerAllowanceBeforeStale, foo.Allowance(ownerAddr, lo.Address()))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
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
	eq(plimit.OrderStatusOpen, expiredCancelSnapshot.Status(time.Now().Unix()))
	testing.SkipHeights(61)
	eq(plimit.OrderStatusExpired, expiredCancelSnapshot.Status(time.Now().Unix()))

	expiredOwnerRefund := lo.CancelOrder(cross(cur), expiredCancelID)
	eq(int64(500), expiredOwnerRefund)
	eq(ownerBeforeExpiredCancel, foo.BalanceOf(ownerAddr))
	eq(inputEscrowBeforeExpiredCancel, foo.BalanceOf(lo.Address()))
	eq(ownerBarBeforeExpiredCancel, bar.BalanceOf(ownerAddr))
	eq(outputEscrowBeforeExpiredCancel, bar.BalanceOf(lo.Address()))
	eq(protocolFeeBeforeExpiredCancel, bar.BalanceOf(protocolFeeAddr))
	eq(ownerAllowanceAfterExpiredCreate, foo.Allowance(ownerAddr, lo.Address()))
	eq(true, lo.GetOrder(expiredCancelID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(expiredCancelID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, expiredCancelID)))
	testing.SetRealm(keeperBRealm)

	cleanupAfterCancel, cleanupAfterCancelCursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	eq(0, cleanupAfterCancel)
	eq(uint64(0), cleanupAfterCancelCursor)
	eq(ownerBeforeExpiredCancel, foo.BalanceOf(ownerAddr))
	eq(inputEscrowBeforeExpiredCancel, foo.BalanceOf(lo.Address()))
	eq(ownerBarBeforeExpiredCancel, bar.BalanceOf(ownerAddr))
	eq(outputEscrowBeforeExpiredCancel, bar.BalanceOf(lo.Address()))
	eq(protocolFeeBeforeExpiredCancel, bar.BalanceOf(protocolFeeAddr))
	eq(ownerAllowanceAfterExpiredCreate, foo.Allowance(ownerAddr, lo.Address()))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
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
	eq(plimit.OrderStatusOpen, cleanupOrderSnapshot.Status(time.Now().Unix()))

	ownerAllowanceAfterCleanupCreate := foo.Allowance(ownerAddr, lo.Address())

	testing.SkipHeights(61)
	eq(plimit.OrderStatusExpired, cleanupOrderSnapshot.Status(time.Now().Unix()))
	testing.SetRealm(keeperARealm)

	cleanupRefunds, cleanupCursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	eq(1, cleanupRefunds)
	eq(uint64(0), cleanupCursor)
	eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(ownerAllowanceAfterCleanupCreate, foo.Allowance(ownerAddr, lo.Address()))
	eq(true, lo.GetOrder(cleanupOrderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(cleanupOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, cleanupOrderID)))
	eq(int64(700), cleanupOrderSnapshot.RemainingInput())
	eq(int64(0), cleanupOrderSnapshot.RefundedInput())
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
	println("[INFO] cleanup before owner cancellation: refunded orders", cleanupRefunds, "cursor", cleanupCursor, "owner input delta", foo.BalanceOf(ownerAddr)-ownerBeforeCleanup, "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBeforeCleanup, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	testing.SetRealm(ownerRealm)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), cleanupOrderID)
	})
	eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	eq(ownerAllowanceAfterCleanupCreate, foo.Allowance(ownerAddr, lo.Address()))
	eq(0, lo.GetOrders().Size())
	eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(0, lo.GetOrdersByOwner().Size())

	testing.SetRealm(keeperARealm)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), cleanupOrderID, 700, routeArr, "100")
	})
	eq(true, lo.GetOrder(cleanupOrderID) == nil)
	eq(ownerBeforeCleanup, foo.BalanceOf(ownerAddr))
	eq(ownerBarStart+cumulativeGross-cumulativeFee, bar.BalanceOf(ownerAddr))
	eq(inputEscrowBeforeCleanup, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBeforeCleanup, bar.BalanceOf(lo.Address()))
	eq(feeBalanceBeforeCleanup, bar.BalanceOf(protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(ownerAllowanceAfterCleanupCreate, foo.Allowance(ownerAddr, lo.Address()))
	eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] post-cleanup cancel/execute both notfound: owner input", foo.BalanceOf(ownerAddr), "owner output", bar.BalanceOf(ownerAddr), "ProtocolFee delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart, "input/output escrow delta", foo.BalanceOf(lo.Address())-inputEscrowStart, bar.BalanceOf(lo.Address())-outputEscrowStart, "indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
	println("[RESULT] final owner net output", bar.BalanceOf(ownerAddr)-ownerBarStart, "fees collected", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarStart, "pending fee", lo.GetPendingProtocolFeeAmount(barPath), "input/output escrow delta", foo.BalanceOf(lo.Address())-inputEscrowStart, bar.BalanceOf(lo.Address())-outputEscrowStart, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func feeFor(cumulativeOutput int64, executionFeeBps int64) int64 {
	return cumulativeOutput * executionFeeBps / 10000
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, ownerAddr)
	tokenFaucet(cur, barPath, ownerAddr)

	testing.SetRealm(ownerRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee500,
		-10000,
		10000,
		"1000000",
		"1000000",
		"0",
		"0",
		time.Now().Unix()+3600,
		ownerAddr,
		"",
	)
}

func tokenFaucet(cur realm, tokenPath string, to address) {
	testing.SetRealm(adminRealm)

	const amount int64 = 5_000_000_000
	if tokenPath == fooPath {
		foo.Transfer(cross(cur), to, amount)
	} else if tokenPath == barPath {
		bar.Transfer(cross(cur), to, amount)
	}
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

// Output:
// [SCENARIO] Limit settlement ordering rejects stale keeper quantity and prevents duplicate refunds or payouts
// [INFO] keeperA first fill: input 400 gross 398 fee 1 owner net 397 remaining 600 indexes 1 1
// [EXPECTED] keeperB stale 1000 rejected: filled 400 remaining 600 gross 398 fee 1 input/output escrow 600 0 fee pending 0 indexes 1 1
// [INFO] keeperB valid retry: input 200 gross 198 incremental fee 1 cumulative gross/fee 596 2 owner net 594 remaining 400
// [INFO] owner canceled remainder: refund 400 filled 600 gross/fee 596 2 indexes 0 0 input escrow delta 0
// [EXPECTED] stale execution after cancellation: order absent, owner net 594 protocol fee delta 2 indexes 0 0
// [INFO] expired owner cancellation before cleanup: refund 500 later cleanup 0 owner input delta 0 input escrow delta 0 indexes 0 0
// [INFO] cleanup before owner cancellation: refunded orders 1 cursor 0 owner input delta 0 input escrow delta 0 indexes 0 0
// [EXPECTED] post-cleanup cancel/execute both notfound: owner input 4998999400 owner output 4999000594 ProtocolFee delta 2 input/output escrow delta 0 0 indexes 0 0
// [RESULT] final owner net output 594 fees collected 2 pending fee 0 input/output escrow delta 0 0 live indexes 0 0
