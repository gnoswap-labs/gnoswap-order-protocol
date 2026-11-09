// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	"gno.land/r/gnoswap/position"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	tokenIn   = "gno.land/r/onbloc/foo.FOO"
	tokenOut  = "gno.land/r/onbloc/bar.BAR"
	routePath = tokenIn + ":" + tokenOut + ":500"
)

var (
	admin             address
	alice             address
	bob               address
	outsider          address
	orderID           uint64
	ownerInputBefore  int64
	ownerOutputBefore int64
	orderSnapshot     plimit.Order
)

func main(cur realm) {
	setup(cur)
	createOwnerOrder(cur)
	fillBeforeClosure(cur)
	cancelDuringClosure(cur)
	cleanupExpiredDuringClosure(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	admin = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice = testutils.TestAddress("limit-owner")
	bob = testutils.TestAddress("limit-executor")
	outsider = testutils.TestAddress("limit-outsider")
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())

	h.RegisterName(admin, "admin")
	h.RegisterName(alice, "owner")
	h.RegisterName(bob, "keeper")
	h.RegisterName(outsider, "outsider")

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)

	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)
	ownerInputBefore = foo.BalanceOf(alice)
	ownerOutputBefore = bar.BalanceOf(alice)

	println()
}

func createOwnerOrder(cur realm) {
	println("[SCENARIO] 1. Create an order before closing Limit execution")

	orderID = h.Create(0, cur, tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	println()
}

func fillBeforeClosure(cur realm) {
	println("[SCENARIO] 2. Keeper fills 500 input before the execution target closes")

	testing.SetRealm(testing.NewUserRealm(bob))

	in1, out1 := h.Execute(0, cur, orderID, 200, routePath, "0")
	in2, out2 := h.Execute(0, cur, orderID, 200, routePath, "0")
	in3, out3 := h.Execute(0, cur, orderID, 100, routePath, "0")

	h.Eq(int64(200), in1)
	h.Eq(int64(200), in2)
	h.Eq(int64(100), in3)

	gross := out1 + out2 + out3
	executionFeeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	h.Eq(ownerOutputBefore+gross-gross*executionFeeRate/10000, bar.BalanceOf(alice))

	orderSnapshot = *lo.GetOrder(orderID)
	h.Eq(int64(500), orderSnapshot.FilledInput())
	h.Eq(int64(500), orderSnapshot.RemainingInput())

	println()
}

func cancelDuringClosure(cur realm) {
	println("[SCENARIO] 3. Owner cancellation refunds the remaining input while execution is closed")

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, true)
	h.Eq(true, keeper.IsTargetClosed(keeper.LimitTarget))

	testing.SetRealm(testing.NewUserRealm(bob))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 100, routePath, "0")
	})
	h.Eq(int64(500), lo.GetOrder(orderID).FilledInput())
	h.Eq(int64(500), lo.GetOrder(orderID).RemainingInput())
	h.Info("closed Limit target rejected keeper execution before owner cancellation")
	h.Detail("Limit target closed", keeper.IsTargetClosed(keeper.LimitTarget))
	testing.SetRealm(testing.NewUserRealm(alice))

	refund := h.Cancel(0, cur, orderID)
	h.Eq(int64(500), refund)
	h.Eq(ownerInputBefore-500, foo.BalanceOf(alice))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(int64(500), orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(int64(500), orderSnapshot.RemainingInput())
	h.Info("owner cancellation succeeded during execution closure")
	h.Detail("prior filled input", orderSnapshot.FilledInput())
	h.Detail("prior remaining input", orderSnapshot.RemainingInput())

	println()
}

func cleanupExpiredDuringClosure(cur realm) {
	println("[SCENARIO] 4. Public expiry cleanup refunds a later order while execution remains closed")

	testing.SetRealm(testing.NewUserRealm(alice))

	expiredID := h.Create(0, cur, tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+300)
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SkipHeights(61)

	expiredSnapshot := *lo.GetOrder(expiredID)
	h.Eq(plimit.OrderStatusExpired, expiredSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(0), expiredSnapshot.RefundedInput())
	h.Eq(int64(1000), expiredSnapshot.RemainingInput())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiredID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiredID)))
	h.Eq(true, keeper.IsTargetClosed(keeper.LimitTarget))
	h.Detail("Limit target closed before cleanup", keeper.IsTargetClosed(keeper.LimitTarget))
	testing.SetRealm(testing.NewUserRealm(outsider))
	h.PrintOrder(expiredID)

	expired, cursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(int64(1000), expiredSnapshot.RemainingInput())
	h.Eq(int64(0), expiredSnapshot.RefundedInput())
	h.Eq(true, lo.GetOrder(expiredID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(expiredID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiredID)))
	h.Eq(ownerInputBefore-500, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(true, keeper.IsTargetClosed(keeper.LimitTarget))
	h.Info("public cleanup removed the expired order during execution closure")
	h.Detail("Limit target closed after cleanup", keeper.IsTargetClosed(keeper.LimitTarget))
	h.Detail("prior canceled order filled input", orderSnapshot.FilledInput())
	h.Detail("prior canceled order remaining snapshot", orderSnapshot.RemainingInput())

	println()
}

// Output:
//
// [SCENARIO] 1. Create an order before closing Limit execution
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. Keeper fills 500 input before the execution target closes
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 0 BAR
//     owner   : paid 198 BAR to owner, input refund 0 FOO
//     total   : filled 200 FOO, pool output 198 BAR, execution fee 0 BAR, remaining 800 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 200 FOO, refunded 0 FOO, remaining 800 FOO
//     output  : gross 198 BAR, execution fee 0 BAR, owner net 198 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 800 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 0 BAR
//     owner   : paid 198 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 396 BAR, execution fee 0 BAR, remaining 600 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 396 BAR, execution fee 0 BAR, owner net 396 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 100 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 100 FOO, pool output 98 BAR, execution fee 0 BAR
//     owner   : paid 98 BAR to owner, input refund 0 FOO
//     total   : filled 500 FOO, pool output 494 BAR, execution fee 0 BAR, remaining 500 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 500 FOO, refunded 0 FOO, remaining 500 FOO
//     output  : gross 494 BAR, execution fee 0 BAR, owner net 494 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Owner cancellation refunds the remaining input while execution is closed
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] closed Limit target rejected keeper execution before owner cancellation
//     Limit target closed: true
// [INFO] CancelOrder #1 by owner
//     refund  : 500 FOO
//     settled : previously filled 500 FOO, gross 494 BAR, execution fee 0 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] owner cancellation succeeded during execution closure
//     prior filled input: 500
//     prior remaining input: 500
//
// [SCENARIO] 4. Public expiry cleanup refunds a later order while execution remains closed
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     Limit target closed before cleanup: true
//     order   : #2 by owner, FOO -> BAR, EXPIRED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #0, requested 10 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] public cleanup removed the expired order during execution closure
//     Limit target closed after cleanup: true
//     prior canceled order filled input: 500
//     prior canceled order remaining snapshot: 500
//
// [SCENARIO] done
