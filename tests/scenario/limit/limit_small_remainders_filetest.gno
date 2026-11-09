// PKGPATH: gno.land/r/demo/main

// Limit order small remainders stay pending until a later fill, owner
// cancellation, or keeper expiry cleanup. Withdrawal halts prevent refunds.

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
	routePath       = fooPath + ":" + barPath + ":500"
	making    int64 = 10_000
	feeRate   int64 = 50
)

var (
	adminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm  = testing.NewUserRealm(adminAddr)
	ownerAddr   = testutils.TestAddress("remainder-owner")
	ownerRealm  = testing.NewUserRealm(ownerAddr)
	keeperAddr  = testutils.TestAddress("remainder-keeper")
	keeperRealm = testing.NewUserRealm(keeperAddr)
)

var (
	orderID           uint64
	ownerInputBefore  int64
	ownerOutputBefore int64
	escrowInputBefore int64
	totalOutput       int64
)

func main(cur realm) {
	setupSmallRemainders(cur)
	scenarioCancelOneUnitRemainder(cur)
	scenarioKeeperRefundsExpiredRemainder(cur)
	scenarioWithdrawalHaltKeepsRemainder(cur)
	scenarioLaterFillCompletesOrder(cur)
	scenarioFullFillCompletesOrder(cur)
	println("[SCENARIO] done")
}

func setupSmallRemainders(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(ownerAddr, "owner")
	h.RegisterName(keeperAddr, "keeper")
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, fooPath, ownerAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, ownerAddr, 5_000_000_000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), feeRate)
	h.PrintConfig()
	testing.SetRealm(ownerRealm)
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), 1_000_000)
	println()
}

func scenarioCancelOneUnitRemainder(cur realm) {
	println("[SCENARIO] 1. A one-unit remainder stays escrowed until the owner cancels")
	createRemainderOrder(cur)
	fillLeavingRemainder(cur, 1)
	testing.SetRealm(ownerRealm)
	h.Eq(int64(1), h.Cancel(0, cur, orderID))
	h.Eq(ownerInputBefore-making+1, foo.BalanceOf(ownerAddr))
	assertClosedOrder()
	println()
}

func scenarioKeeperRefundsExpiredRemainder(cur realm) {
	println("[SCENARIO] 2. The keeper refunds a 99-unit remainder through expiry cleanup")
	createRemainderOrder(cur)
	fillLeavingRemainder(cur, 99)
	testing.SkipHeights(121)
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(orderID).Status(time.Now().Unix()))
	h.PrintOrder(orderID)

	count, cursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Eq(ownerInputBefore-making+99, foo.BalanceOf(ownerAddr))
	assertClosedOrder()
	println()
}

func scenarioWithdrawalHaltKeepsRemainder(cur realm) {
	println("[SCENARIO] 3. A withdrawal halt keeps a 100-unit remainder escrowed until cancellation resumes")
	createRemainderOrder(cur)
	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	fillLeavingRemainder(cur, 100)
	testing.SetRealm(ownerRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	h.Eq(int64(100), lo.GetOrder(orderID).RemainingInput())
	h.Eq(ownerInputBefore-making, foo.BalanceOf(ownerAddr))
	h.Eq(escrowInputBefore+100, foo.BalanceOf(lo.Address()))

	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
	testing.SetRealm(ownerRealm)
	h.Eq(int64(100), h.Cancel(0, cur, orderID))
	h.Eq(ownerInputBefore-making+100, foo.BalanceOf(ownerAddr))
	assertClosedOrder()
	println()
}

func scenarioLaterFillCompletesOrder(cur realm) {
	println("[SCENARIO] 4. A later fill consumes the 101-unit remainder and completes the order")
	createRemainderOrder(cur)
	fillLeavingRemainder(cur, 101)

	actual, output := h.Execute(0, cur, orderID, 101, routePath, "0")
	totalOutput += output

	h.Eq(int64(101), actual)
	h.Eq(ownerInputBefore-making, foo.BalanceOf(ownerAddr))
	assertClosedOrder()
	println()
}

func scenarioFullFillCompletesOrder(cur realm) {
	println("[SCENARIO] 5. A full fill completes the order without refunding input")
	createRemainderOrder(cur)
	testing.SetRealm(keeperRealm)

	actual, output := h.Execute(0, cur, orderID, making, routePath, "0")
	totalOutput = output

	h.Eq(making, actual)
	h.Eq(ownerInputBefore-making, foo.BalanceOf(ownerAddr))
	assertClosedOrder()
	println()
}

func createRemainderOrder(cur realm) {
	testing.SetRealm(ownerRealm)

	ownerInputBefore = foo.BalanceOf(ownerAddr)
	ownerOutputBefore = bar.BalanceOf(ownerAddr)
	escrowInputBefore = foo.BalanceOf(lo.Address())
	totalOutput = 0
	orderID = h.Create(0, cur, fooPath, barPath, making, 1, 0, time.Now().Unix()+600)
}

func fillLeavingRemainder(cur realm, remainder int64) {
	testing.SetRealm(keeperRealm)

	actual, output := h.Execute(0, cur, orderID, making-remainder, routePath, "0")
	totalOutput = output

	h.Eq(making-remainder, actual)
	h.Eq(ownerInputBefore-making, foo.BalanceOf(ownerAddr))
	h.Eq(escrowInputBefore+remainder, foo.BalanceOf(lo.Address()))
	h.Eq(ownerOutputBefore+totalOutput-h.FeeFor(totalOutput, feeRate), bar.BalanceOf(ownerAddr))

	order := lo.GetOrder(orderID)
	h.Ok(order != nil, "positive residual must remain pending")
	h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
	h.Eq(actual, order.FilledInput())
	h.Eq(remainder, order.RemainingInput())
	h.Eq(int64(0), order.RefundedInput())
	h.OrderIndexes(true, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
}

func assertClosedOrder() {
	h.Eq(escrowInputBefore, foo.BalanceOf(lo.Address()))
	h.Eq(ownerOutputBefore+totalOutput-h.FeeFor(totalOutput, feeRate), bar.BalanceOf(ownerAddr))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 1. A one-unit remainder stays escrowed until the owner cancels
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 1 BAR
//     debited : 10000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 9999 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 9999 FOO, pool output 9954 BAR, execution fee 49 BAR
//     owner   : paid 9905 BAR to owner, input refund 0 FOO
//     total   : filled 9999 FOO, pool output 9954 BAR, execution fee 49 BAR, remaining 1 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 9999 FOO, refunded 0 FOO, remaining 1 FOO
//     output  : gross 9954 BAR, execution fee 49 BAR, owner net 9905 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #1 by owner
//     refund  : 1 FOO
//     settled : previously filled 9999 FOO, gross 9954 BAR, execution fee 49 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. The keeper refunds a 99-unit remainder through expiry cleanup
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 1 BAR
//     debited : 10000 FOO from owner
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #2 by keeper
//     input   : cap 9901 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 9901 FOO, pool output 9780 BAR, execution fee 48 BAR
//     owner   : paid 9732 BAR to owner, input refund 0 FOO
//     total   : filled 9901 FOO, pool output 9780 BAR, execution fee 48 BAR, remaining 99 FOO
//     order   : #2 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 9901 FOO, refunded 0 FOO, remaining 99 FOO
//     output  : gross 9780 BAR, execution fee 48 BAR, owner net 9732 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 99 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     order   : #2 by owner, FOO -> BAR, EXPIRED
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 9901 FOO, refunded 0 FOO, remaining 99 FOO
//     output  : gross 9780 BAR, execution fee 48 BAR, owner net 9732 BAR
//     indexes : 1 global, 1 owner entries
// [INFO] CleanupExpiredOrders by keeper
//     input   : after order #0, requested 10 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. A withdrawal halt keeps a 100-unit remainder escrowed until cancellation resumes
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 1 BAR
//     debited : 10000 FOO from owner
//     order   : #3 by owner, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234569095
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #3 by keeper
//     input   : cap 9900 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 9900 FOO, pool output 9704 BAR, execution fee 48 BAR
//     owner   : paid 9656 BAR to owner, input refund 0 FOO
//     total   : filled 9900 FOO, pool output 9704 BAR, execution fee 48 BAR, remaining 100 FOO
//     order   : #3 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234569095
//     settled : filled 9900 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 9704 BAR, execution fee 48 BAR, owner net 9656 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-027]"
// [INFO] CancelOrder #3 by owner
//     refund  : 100 FOO
//     settled : previously filled 9900 FOO, gross 9704 BAR, execution fee 48 BAR
//     order   : #3 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. A later fill consumes the 101-unit remainder and completes the order
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 1 BAR
//     debited : 10000 FOO from owner
//     order   : #4 by owner, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234569095
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #4 by keeper
//     input   : cap 9899 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 9899 FOO, pool output 9629 BAR, execution fee 48 BAR
//     owner   : paid 9581 BAR to owner, input refund 0 FOO
//     total   : filled 9899 FOO, pool output 9629 BAR, execution fee 48 BAR, remaining 101 FOO
//     order   : #4 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234569095
//     settled : filled 9899 FOO, refunded 0 FOO, remaining 101 FOO
//     output  : gross 9629 BAR, execution fee 48 BAR, owner net 9581 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 101 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #4 by keeper
//     input   : cap 101 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 101 FOO, pool output 96 BAR, execution fee 0 BAR
//     owner   : paid 96 BAR to owner, input refund 0 FOO
//     total   : filled 10000 FOO, pool output 9725 BAR, execution fee 48 BAR, remaining 0 FOO
//     order   : #4 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 5. A full fill completes the order without refunding input
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 1 BAR
//     debited : 10000 FOO from owner
//     order   : #5 by owner, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 1 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234569095
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #5 by keeper
//     input   : cap 10000 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 10000 FOO, pool output 9651 BAR, execution fee 48 BAR
//     owner   : paid 9603 BAR to owner, input refund 0 FOO
//     total   : filled 10000 FOO, pool output 9651 BAR, execution fee 48 BAR, remaining 0 FOO
//     order   : #5 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
