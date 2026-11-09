// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	"gno.land/p/gnoswap/order/access/manager/v0"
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
	"gno.land/r/gnoswap/router"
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
	admin                                                address
	alice                                                address
	bob                                                  address
	outsider                                             address
	protocolFeeAddr                                      address
	routerAddr                                           address
	orderID                                              uint64
	ownerOutputBefore                                    int64
	executionFeeRate                                     int64
	cumulativeGross                                      int64
	cumulativeFee, protocolFeeBefore, outputEscrowBefore int64
)

func main(cur realm) {
	setup(cur)
	createOpenOrder(cur)
	establishPartialFill(cur)
	rejectClosedTarget(cur)
	reopenTargetAndFill(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	admin = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice = testutils.TestAddress("limit-owner")
	bob = testutils.TestAddress("limit-executor")
	outsider = testutils.TestAddress("limit-outsider")
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	routerAddr = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())

	h.RegisterName(admin, "admin")
	h.RegisterName(alice, "owner")
	h.RegisterName(bob, "keeper")
	h.RegisterName(outsider, "outsider")

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), 100)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Eq(int64(100), lo.GetConfig().ExecutionFeeRate())
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)

	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)

	println()
}

func createOpenOrder(cur realm) {
	println("[SCENARIO] 1. Create an open Limit order before changing keeper target access")

	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore = bar.BalanceOf(alice)
	orderID = h.Create(0, cur, tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	executionFeeRate = lo.GetOrder(orderID).ExecutionFeeRate()
	h.Eq(int64(100), executionFeeRate)
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	println()
}

func establishPartialFill(cur realm) {
	println("[SCENARIO] 2. The granted Limit keeper establishes the order's partial fill")

	testing.SetRealm(testing.NewUserRealm(bob))

	protocolFeeBefore = bar.BalanceOf(protocolFeeAddr)
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	before1 := *lo.GetOrder(orderID)
	in1, out1 := h.Execute(0, cur, orderID, 200, routePath, "0")
	fee1 := h.FeeFor(before1.GrossOutput()+out1, before1.ExecutionFeeRate()) - before1.ExecutionFee()
	before2 := *lo.GetOrder(orderID)
	in2, out2 := h.Execute(0, cur, orderID, 200, routePath, "0")
	fee2 := h.FeeFor(before2.GrossOutput()+out2, before2.ExecutionFeeRate()) - before2.ExecutionFee()
	h.Ok(fee1 > 0, "first partial fill must charge a positive execution fee")
	h.Ok(fee2 > 0, "second partial fill must charge its positive cumulative fee delta")
	h.Eq(int64(200), in1)
	h.Eq(int64(200), in2)

	cumulativeGross = out1 + out2
	cumulativeFee = h.FeeFor(cumulativeGross, executionFeeRate)
	h.Eq(fee1+fee2, cumulativeFee)
	h.Eq(ownerOutputBefore+cumulativeGross-cumulativeFee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+cumulativeFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))

	println()
}

func rejectClosedTarget(cur realm) {
	println("[SCENARIO] 3. A closed target rejects the public selector without changing the order")

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, true)
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, manager.PublicRole)
	h.Eq(true, keeper.IsTargetClosed(keeper.LimitTarget))

	testing.SetRealm(testing.NewUserRealm(outsider))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 100, routePath, "0")
	})
	h.Eq(int64(400), lo.GetOrder(orderID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(orderID).RemainingInput())
	h.Eq(ownerOutputBefore+cumulativeGross-cumulativeFee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+cumulativeFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Info("closed-target rejection preserved the existing partial fill and forwarded fees")
	h.Detail("Limit target closed", keeper.IsTargetClosed(keeper.LimitTarget))
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBefore)
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println()
}

func reopenTargetAndFill(cur realm) {
	println("[SCENARIO] 4. Reopening the target permits another public partial fill")

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, false)
	testing.SetRealm(testing.NewUserRealm(outsider))

	before := *lo.GetOrder(orderID)
	in3, out3 := h.Execute(0, cur, orderID, 100, routePath, "0")
	fee3 := h.FeeFor(before.GrossOutput()+out3, before.ExecutionFeeRate()) - before.ExecutionFee()
	h.Ok(fee3 > 0, "reopened target fill must charge its positive cumulative fee delta")
	h.Eq(int64(100), in3)

	cumulativeGross = before.GrossOutput() + out3
	cumulativeFee = h.FeeFor(cumulativeGross, executionFeeRate)
	h.Eq(ownerOutputBefore+cumulativeGross-cumulativeFee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+cumulativeFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(500), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))

	orderSnapshot := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, orderSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(500), orderSnapshot.FilledInput())
	h.Eq(executionFeeRate, orderSnapshot.ExecutionFeeRate())
	h.Eq(cumulativeGross, orderSnapshot.GrossOutput())
	h.Eq(cumulativeFee, orderSnapshot.ExecutionFee())
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBefore)

	println()
}

// Output:
//
// [SCENARIO] 1. Create an open Limit order before changing keeper target access
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. The granted Limit keeper establishes the order's partial fill
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to owner, input refund 0 FOO
//     total   : filled 200 FOO, pool output 198 BAR, execution fee 1 BAR, remaining 800 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 200 FOO, refunded 0 FOO, remaining 800 FOO
//     output  : gross 198 BAR, execution fee 1 BAR, owner net 197 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 800 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 2 BAR
//     owner   : paid 196 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 396 BAR, execution fee 3 BAR, remaining 600 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 396 BAR, execution fee 3 BAR, owner net 393 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. A closed target rejects the public selector without changing the order
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] closed-target rejection preserved the existing partial fill and forwarded fees
//     Limit target closed: true
//     ProtocolFee BAR delta: 3
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 396 BAR, execution fee 3 BAR, owner net 393 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. Reopening the target permits another public partial fill
// [INFO] ExecuteOrderSingle #1 by outsider
//     input   : cap 100 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 100 FOO, pool output 98 BAR, execution fee 1 BAR
//     owner   : paid 97 BAR to owner, input refund 0 FOO
//     total   : filled 500 FOO, pool output 494 BAR, execution fee 4 BAR, remaining 500 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 500 FOO, refunded 0 FOO, remaining 500 FOO
//     output  : gross 494 BAR, execution fee 4 BAR, owner net 490 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     ProtocolFee BAR delta: 4
//
// [SCENARIO] done
