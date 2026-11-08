// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/router"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
	making     int64  = 1_000_000
	taking     int64  = 500_000
	maxInput   int64  = making
	routerRate uint64 = 15
	orderRate  int64  = 50
	priceTick         = 100
)

var (
	adminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm  = testing.NewUserRealm(adminAddr)
	routerAddr  = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	protocolFee = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	ownerAddr   = testutils.TestAddress("ls-forward-owner")
	ownerRealm  = testing.NewUserRealm(ownerAddr)
	keeperAddr  = testutils.TestAddress("ls-forward-keeper")
	keeperRealm = testing.NewUserRealm(keeperAddr)
	fooPath     = "gno.land/r/onbloc/foo.FOO"
	barPath     = "gno.land/r/onbloc/bar.BAR"
	route       = fooPath + ":" + barPath + ":500"
)

func main(cur realm) {
	setup(cur)
	runForwardLimit(cur)
	println("[SCENARIO] done")
}

func setup(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(ownerAddr, "owner")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(protocolFee, "ProtocolFee")

	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, ownerAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, ownerAddr, 5_000_000_000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	router.SetSwapFee(cross(cur), routerRate)
	lo.SetExecutionFeeRate(cross(cur), orderRate)

	testing.SetRealm(ownerRealm)
	h.Mint(0, cur, fee500, "10000000")
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bar.Approve(cross(cur), lo.Address(), maxApprove)

	h.PrintConfig()
}

func runForwardLimit(cur realm) {
	println("[SCENARIO] 1. FOO to BAR stops at the finite price limit")
	testing.SetRealm(ownerRealm)

	ownerFooBefore := foo.BalanceOf(ownerAddr)
	ownerBarBefore := bar.BalanceOf(ownerAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	protocolFeeBefore := bar.BalanceOf(protocolFee)

	orderID := h.Create(0, cur, fooPath, barPath, making, taking, 0, time.Now().Unix()+3600)
	h.Eq(ownerFooBefore-making, foo.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBefore+making, foo.BalanceOf(lo.Address()))

	testing.SetRealm(keeperRealm)

	before := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusOpen, before.Status(time.Now().Unix()))

	limit := gnsmath.TickMathGetSqrtRatioAtTick(priceTick).ToString()
	actualInput, routerNet := lo.ExecuteOrderSingle(cross(cur), orderID, maxInput, route, limit)

	h.Ok(actualInput > 0 && actualInput < maxInput, "finite FOO-to-BAR price limit must leave part of the requested input unused")
	h.Ok(routerNet > 0, "finite FOO-to-BAR price limit must produce output")
	orderFee := h.FeeFor(before.GrossOutput()+routerNet, before.ExecutionFeeRate()) - before.ExecutionFee()
	h.Ok(orderFee > 0, "forward partial fill must accrue an execution fee")

	minOwnerNet, err := before.MinimumUserOutput(actualInput)
	if err != nil {
		panic(err.Error())
	}

	h.Ok(routerNet-orderFee >= minOwnerNet, "owner-net output must meet the order minimum for actual input consumed")

	partial := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partial.Status(time.Now().Unix()))
	h.Eq(actualInput, partial.FilledInput())
	h.Eq(making-actualInput, partial.RemainingInput())
	h.Eq(int64(0), partial.RefundedInput())
	h.Eq(routerNet, partial.GrossOutput())
	h.Eq(orderFee, partial.ExecutionFee())
	h.Eq(ownerFooBefore-making, foo.BalanceOf(ownerAddr))
	h.Eq(ownerBarBefore+routerNet-orderFee, bar.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBefore+partial.RemainingInput(), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))

	routerFee := bar.BalanceOf(protocolFee) - protocolFeeBefore - orderFee
	h.Ok(routerFee > 0, "forward partial fill must pay a nonzero router fee")
	h.Eq(h.FeeFor(routerNet+routerFee, int64(routerRate)), routerFee)
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFee))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))

	poolPath := pool.GetPoolPath(fooPath, barPath, fee500)

	poolSqrt, err := pool.GetSlot0SqrtPriceX96(poolPath)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(limit, poolSqrt)

	poolTick, err := pool.GetSlot0Tick(poolPath)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(int32(priceTick), poolTick)

	h.Info("ExecuteOrderSingle finite-limit fill by keeper")
	h.Detail("cap", h.Amount(maxInput, fooPath))
	h.Detail("actual", h.Amount(actualInput, fooPath))
	h.Detail("remaining", h.Amount(partial.RemainingInput(), fooPath))
	h.Detail("router net", h.Amount(routerNet, barPath))
	h.Detail("router fee", h.Amount(routerFee, barPath))
	h.Detail("order fee", h.Amount(orderFee, barPath))
	h.Detail("owner payout", h.Amount(routerNet-orderFee, barPath))
	h.Detail("pool tick", poolTick)
	h.PrintOrder(orderID)
	h.PrintEscrow()
	println()

	completeForwardResidual(cur, orderID, ownerFooBefore, ownerBarBefore, inputEscrowBefore, outputEscrowBefore)
}

func completeForwardResidual(cur realm, orderID uint64, ownerFooBefore, ownerBarBefore, inputEscrowBefore, outputEscrowBefore int64) {
	println("[SCENARIO] 2. Complete the FOO residual with a zero price limit")

	before := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, before.Status(time.Now().Unix()))
	remaining := before.RemainingInput()
	protocolFeeBefore := bar.BalanceOf(protocolFee)

	actualInput, routerNet := lo.ExecuteOrderSingle(cross(cur), orderID, remaining, route, "0")
	h.Eq(remaining, actualInput)
	h.Ok(routerNet > 0, "zero price limit must consume the residual and return output")

	totalGross := before.GrossOutput() + routerNet
	totalOrderFee := h.FeeFor(totalGross, before.ExecutionFeeRate())
	orderFee := totalOrderFee - before.ExecutionFee()
	h.Ok(orderFee > 0, "residual fill must add its cumulative execution-fee delta")
	h.Eq(ownerFooBefore-making, foo.BalanceOf(ownerAddr))
	h.Eq(ownerBarBefore+totalGross-totalOrderFee, bar.BalanceOf(ownerAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	routerFee := bar.BalanceOf(protocolFee) - protocolFeeBefore - orderFee
	h.Ok(routerFee > 0, "residual fill must pay a nonzero router fee")
	h.Eq(h.FeeFor(routerNet+routerFee, int64(routerRate)), routerFee)
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFee))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))

	h.Info("ExecuteOrderSingle zero-limit residual fill by keeper")
	h.Detail("cap", h.Amount(remaining, fooPath))
	h.Detail("actual", h.Amount(actualInput, fooPath))
	h.Detail("remaining", h.Amount(int64(0), fooPath))
	h.Detail("router net", h.Amount(routerNet, barPath))
	h.Detail("router fee", h.Amount(routerFee, barPath))
	h.Detail("order fee", h.Amount(orderFee, barPath))
	h.Detail("owner payout", h.Amount(routerNet-orderFee, barPath))
	h.PrintOrder(orderID)
	h.PrintEscrow()
	println()
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. FOO to BAR stops at the finite price limit
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000000 FOO, minimum output 500000 BAR
//     debited : 1000000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000000 FOO for 500000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle finite-limit fill by keeper
//     cap     : 1000000 FOO
//     actual  : 127456 FOO
//     remaining: 872544 FOO
//     router net: 126566 BAR
//     router fee: 190 BAR
//     order fee: 632 BAR
//     owner payout: 125934 BAR
//     pool tick: 100
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000000 FOO for 500000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 127456 FOO, refunded 0 FOO, remaining 872544 FOO
//     output  : gross 126566 BAR, execution fee 632 BAR, owner net 125934 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 872544 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. Complete the FOO residual with a zero price limit
// [INFO] ExecuteOrderSingle zero-limit residual fill by keeper
//     cap     : 872544 FOO
//     actual  : 872544 FOO
//     remaining: 0 FOO
//     router net: 833671 BAR
//     router fee: 1252 BAR
//     order fee: 4169 BAR
//     owner payout: 829502 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
