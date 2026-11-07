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
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	limitSingleForwardFeeTier    uint32 = 500
	limitSingleForwardMaxApprove int64  = 9223372036854775806
	limitSingleForwardMaking     int64  = 1000000
	limitSingleForwardTaking     int64  = 500000
	limitSingleForwardMaxInput   int64  = limitSingleForwardMaking
	limitSingleForwardFeeRate    int64  = 50
	limitSingleForwardPriceTick         = 100
)

var (
	limitSingleForwardAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	limitSingleForwardAdminRealm  = testing.NewUserRealm(limitSingleForwardAdminAddr)
	limitSingleForwardRouterAddr  = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	limitSingleForwardProtocolFee = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	limitSingleForwardOwnerAddr   = testutils.TestAddress("ls-forward-owner")
	limitSingleForwardOwnerRealm  = testing.NewUserRealm(limitSingleForwardOwnerAddr)
	limitSingleForwardKeeperAddr  = testutils.TestAddress("ls-forward-keeper")
	limitSingleForwardKeeperRealm = testing.NewUserRealm(limitSingleForwardKeeperAddr)
	limitSingleForwardFooPath     = "gno.land/r/onbloc/foo.FOO"
	limitSingleForwardBarPath     = "gno.land/r/onbloc/bar.BAR"
	limitSingleForwardRoute       = limitSingleForwardFooPath + ":" + limitSingleForwardBarPath + ":500"
)

func main(cur realm) {
	println("[SCENARIO] FOO to BAR stops at a finite price limit, then completes the residual with zero limit")
	setupLimitSingleForward(cur)
	fillLimitSingleForwardAtPriceLimit(cur)
	completeLimitSingleForwardResidual(cur)
	println("[SCENARIO] done")
}

func setupLimitSingleForward(cur realm) {
	testing.SetRealm(limitSingleForwardAdminRealm)
	h.CreatePool(0, cur, limitSingleForwardFeeTier)
	h.Fund(0, cur, limitSingleForwardFooPath, limitSingleForwardOwnerAddr, 5000000000)
	h.Fund(0, cur, limitSingleForwardBarPath, limitSingleForwardOwnerAddr, 5000000000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, limitSingleForwardKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), limitSingleForwardFeeRate)

	testing.SetRealm(limitSingleForwardOwnerRealm)
	h.Mint(0, cur, limitSingleForwardFeeTier, "10000000")
	foo.Approve(cross(cur), lo.Address(), limitSingleForwardMaxApprove)
	bar.Approve(cross(cur), lo.Address(), limitSingleForwardMaxApprove)
}

func fillLimitSingleForwardAtPriceLimit(cur realm) {
	testing.SetRealm(limitSingleForwardOwnerRealm)

	ownerFooBefore := foo.BalanceOf(limitSingleForwardOwnerAddr)
	ownerBarBefore := bar.BalanceOf(limitSingleForwardOwnerAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	protocolFeeBefore := bar.BalanceOf(limitSingleForwardProtocolFee)

	orderID := lo.CreateOrder(
		cross(cur), limitSingleForwardFooPath, limitSingleForwardBarPath,
		limitSingleForwardMaking, limitSingleForwardTaking, 0, time.Now().Unix()+3600,
	)
	h.Eq(ownerFooBefore-limitSingleForwardMaking, foo.BalanceOf(limitSingleForwardOwnerAddr))
	h.Eq(inputEscrowBefore+limitSingleForwardMaking, foo.BalanceOf(lo.Address()))

	testing.SetRealm(limitSingleForwardKeeperRealm)

	before := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusOpen, before.Status(time.Now().Unix()))

	priceLimit := gnsmath.TickMathGetSqrtRatioAtTick(limitSingleForwardPriceTick).ToString()
	actualInput, routerOutput := lo.ExecuteOrderSingle(
		cross(cur), orderID, limitSingleForwardMaxInput, limitSingleForwardRoute, priceLimit,
	)

	h.Ok(actualInput > 0 && actualInput < limitSingleForwardMaxInput, "finite FOO-to-BAR price limit must leave part of the requested input unused")
	h.Ok(routerOutput > 0, "finite FOO-to-BAR price limit must produce output")
	fee := h.FeeFor(before.GrossOutput()+routerOutput, before.ExecutionFeeRate()) - before.ExecutionFee()
	h.Ok(fee > 0, "forward partial fill must accrue an execution fee")

	minimumOwnerNet, err := before.MinimumUserOutput(actualInput)
	if err != nil {
		panic(err.Error())
	}

	h.Ok(routerOutput-fee >= minimumOwnerNet, "owner-net output must meet the order minimum for actual input consumed")

	partial := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partial.Status(time.Now().Unix()))
	h.Eq(actualInput, partial.FilledInput())
	h.Eq(limitSingleForwardMaking-actualInput, partial.RemainingInput())
	h.Eq(int64(0), partial.RefundedInput())
	h.Eq(routerOutput, partial.GrossOutput())
	h.Eq(fee, partial.ExecutionFee())
	h.Eq(ownerFooBefore-limitSingleForwardMaking, foo.BalanceOf(limitSingleForwardOwnerAddr))
	h.Eq(ownerBarBefore+routerOutput-fee, bar.BalanceOf(limitSingleForwardOwnerAddr))
	h.Eq(inputEscrowBefore+partial.RemainingInput(), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeBefore+fee, bar.BalanceOf(limitSingleForwardProtocolFee))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleForwardRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleForwardRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleForwardProtocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleForwardProtocolFee))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(limitSingleForwardBarPath))

	completeLimitSingleForwardResidualState = forwardResidualState{
		orderID:       orderID,
		ownerFoo:      ownerFooBefore,
		ownerBar:      ownerBarBefore,
		inputEscrow:   inputEscrowBefore,
		outputEscrow:  outputEscrowBefore,
		protocolFee:   protocolFeeBefore,
		grossOutput:   routerOutput,
		cumulativeFee: fee,
	}
}

type forwardResidualState struct {
	orderID       uint64
	ownerFoo      int64
	ownerBar      int64
	inputEscrow   int64
	outputEscrow  int64
	protocolFee   int64
	grossOutput   int64
	cumulativeFee int64
}

var completeLimitSingleForwardResidualState forwardResidualState

func completeLimitSingleForwardResidual(cur realm) {
	state := completeLimitSingleForwardResidualState
	before := *lo.GetOrder(state.orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, before.Status(time.Now().Unix()))
	remaining := before.RemainingInput()

	actualInput, routerOutput := lo.ExecuteOrderSingle(
		cross(cur), state.orderID, remaining, limitSingleForwardRoute, "0",
	)
	h.Eq(remaining, actualInput)
	h.Ok(routerOutput > 0, "zero price limit must consume the residual and return output")

	cumulativeGross := state.grossOutput + routerOutput
	cumulativeFee := h.FeeFor(cumulativeGross, before.ExecutionFeeRate())
	fillFee := cumulativeFee - state.cumulativeFee
	h.Ok(fillFee > 0, "residual fill must add its cumulative execution-fee delta")
	h.Eq(state.ownerFoo-limitSingleForwardMaking, foo.BalanceOf(limitSingleForwardOwnerAddr))
	h.Eq(state.ownerBar+cumulativeGross-cumulativeFee, bar.BalanceOf(limitSingleForwardOwnerAddr))
	h.Eq(state.inputEscrow, foo.BalanceOf(lo.Address()))
	h.Eq(state.outputEscrow, bar.BalanceOf(lo.Address()))
	h.Eq(state.protocolFee+cumulativeFee, bar.BalanceOf(limitSingleForwardProtocolFee))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleForwardRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleForwardRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleForwardProtocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleForwardProtocolFee))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(limitSingleForwardBarPath))
	h.Eq(true, lo.GetOrder(state.orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(limitSingleForwardOwnerAddr, state.orderID)))
}

// Output:
// [SCENARIO] FOO to BAR stops at a finite price limit, then completes the residual with zero limit
// [SCENARIO] done
