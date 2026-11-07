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
	limitSingleReverseFeeTier    uint32 = 500
	limitSingleReverseMaxApprove int64  = 9223372036854775806
	limitSingleReverseMaking     int64  = 1000000
	limitSingleReverseTaking     int64  = 500000
	limitSingleReverseMaxInput   int64  = limitSingleReverseMaking
	limitSingleReverseFeeRate    int64  = 50
	limitSingleReversePriceTick         = -100
)

var (
	limitSingleReverseAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	limitSingleReverseAdminRealm  = testing.NewUserRealm(limitSingleReverseAdminAddr)
	limitSingleReverseRouterAddr  = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	limitSingleReverseProtocolFee = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	limitSingleReverseOwnerAddr   = testutils.TestAddress("ls-reverse-owner")
	limitSingleReverseOwnerRealm  = testing.NewUserRealm(limitSingleReverseOwnerAddr)
	limitSingleReverseKeeperAddr  = testutils.TestAddress("ls-reverse-keeper")
	limitSingleReverseKeeperRealm = testing.NewUserRealm(limitSingleReverseKeeperAddr)
	limitSingleReverseFooPath     = "gno.land/r/onbloc/foo.FOO"
	limitSingleReverseBarPath     = "gno.land/r/onbloc/bar.BAR"
	limitSingleReverseRoute       = limitSingleReverseBarPath + ":" + limitSingleReverseFooPath + ":500"
)

func main(cur realm) {
	println("[SCENARIO] BAR to FOO stops at a finite price limit, then completes the residual with zero limit")
	setupLimitSingleReverse(cur)
	fillLimitSingleReverseAtPriceLimit(cur)
	completeLimitSingleReverseResidual(cur)
	println("[SCENARIO] done")
}

func setupLimitSingleReverse(cur realm) {
	testing.SetRealm(limitSingleReverseAdminRealm)
	h.CreatePool(0, cur, limitSingleReverseFeeTier)
	h.Fund(0, cur, limitSingleReverseFooPath, limitSingleReverseOwnerAddr, 5000000000)
	h.Fund(0, cur, limitSingleReverseBarPath, limitSingleReverseOwnerAddr, 5000000000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, limitSingleReverseKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), limitSingleReverseFeeRate)

	testing.SetRealm(limitSingleReverseOwnerRealm)
	h.Mint(0, cur, limitSingleReverseFeeTier, "10000000")
	foo.Approve(cross(cur), lo.Address(), limitSingleReverseMaxApprove)
	bar.Approve(cross(cur), lo.Address(), limitSingleReverseMaxApprove)
}

func fillLimitSingleReverseAtPriceLimit(cur realm) {
	testing.SetRealm(limitSingleReverseOwnerRealm)

	ownerBarBefore := bar.BalanceOf(limitSingleReverseOwnerAddr)
	ownerFooBefore := foo.BalanceOf(limitSingleReverseOwnerAddr)
	inputEscrowBefore := bar.BalanceOf(lo.Address())
	outputEscrowBefore := foo.BalanceOf(lo.Address())
	protocolFeeBefore := foo.BalanceOf(limitSingleReverseProtocolFee)

	orderID := lo.CreateOrder(
		cross(cur), limitSingleReverseBarPath, limitSingleReverseFooPath,
		limitSingleReverseMaking, limitSingleReverseTaking, 0, time.Now().Unix()+3600,
	)
	h.Eq(ownerBarBefore-limitSingleReverseMaking, bar.BalanceOf(limitSingleReverseOwnerAddr))
	h.Eq(inputEscrowBefore+limitSingleReverseMaking, bar.BalanceOf(lo.Address()))

	testing.SetRealm(limitSingleReverseKeeperRealm)

	before := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusOpen, before.Status(time.Now().Unix()))

	priceLimit := gnsmath.TickMathGetSqrtRatioAtTick(limitSingleReversePriceTick).ToString()
	actualInput, routerOutput := lo.ExecuteOrderSingle(
		cross(cur), orderID, limitSingleReverseMaxInput, limitSingleReverseRoute, priceLimit,
	)

	h.Ok(actualInput > 0 && actualInput < limitSingleReverseMaxInput, "finite BAR-to-FOO price limit must leave part of the requested input unused")
	h.Ok(routerOutput > 0, "finite BAR-to-FOO price limit must produce output")
	fee := h.FeeFor(before.GrossOutput()+routerOutput, before.ExecutionFeeRate()) - before.ExecutionFee()
	h.Ok(fee > 0, "reverse partial fill must accrue an execution fee")

	minimumOwnerNet, err := before.MinimumUserOutput(actualInput)
	if err != nil {
		panic(err.Error())
	}

	h.Ok(routerOutput-fee >= minimumOwnerNet, "owner-net output must meet the reverse order minimum for actual input consumed")

	partial := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partial.Status(time.Now().Unix()))
	h.Eq(actualInput, partial.FilledInput())
	h.Eq(limitSingleReverseMaking-actualInput, partial.RemainingInput())
	h.Eq(int64(0), partial.RefundedInput())
	h.Eq(routerOutput, partial.GrossOutput())
	h.Eq(fee, partial.ExecutionFee())
	h.Eq(ownerBarBefore-limitSingleReverseMaking, bar.BalanceOf(limitSingleReverseOwnerAddr))
	h.Eq(ownerFooBefore+routerOutput-fee, foo.BalanceOf(limitSingleReverseOwnerAddr))
	h.Eq(inputEscrowBefore+partial.RemainingInput(), bar.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(protocolFeeBefore+fee, foo.BalanceOf(limitSingleReverseProtocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleReverseRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleReverseRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleReverseProtocolFee))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleReverseProtocolFee))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(limitSingleReverseFooPath))

	completeLimitSingleReverseResidualState = reverseResidualState{
		orderID:       orderID,
		ownerBar:      ownerBarBefore,
		ownerFoo:      ownerFooBefore,
		inputEscrow:   inputEscrowBefore,
		outputEscrow:  outputEscrowBefore,
		protocolFee:   protocolFeeBefore,
		grossOutput:   routerOutput,
		cumulativeFee: fee,
	}
}

type reverseResidualState struct {
	orderID       uint64
	ownerBar      int64
	ownerFoo      int64
	inputEscrow   int64
	outputEscrow  int64
	protocolFee   int64
	grossOutput   int64
	cumulativeFee int64
}

var completeLimitSingleReverseResidualState reverseResidualState

func completeLimitSingleReverseResidual(cur realm) {
	state := completeLimitSingleReverseResidualState
	before := *lo.GetOrder(state.orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, before.Status(time.Now().Unix()))
	remaining := before.RemainingInput()

	actualInput, routerOutput := lo.ExecuteOrderSingle(
		cross(cur), state.orderID, remaining, limitSingleReverseRoute, "0",
	)
	h.Eq(remaining, actualInput)
	h.Ok(routerOutput > 0, "zero price limit must consume the residual and return output")

	cumulativeGross := state.grossOutput + routerOutput
	cumulativeFee := h.FeeFor(cumulativeGross, before.ExecutionFeeRate())
	fillFee := cumulativeFee - state.cumulativeFee
	h.Ok(fillFee > 0, "residual fill must add its cumulative execution-fee delta")
	h.Eq(state.ownerBar-limitSingleReverseMaking, bar.BalanceOf(limitSingleReverseOwnerAddr))
	h.Eq(state.ownerFoo+cumulativeGross-cumulativeFee, foo.BalanceOf(limitSingleReverseOwnerAddr))
	h.Eq(state.inputEscrow, bar.BalanceOf(lo.Address()))
	h.Eq(state.outputEscrow, foo.BalanceOf(lo.Address()))
	h.Eq(state.protocolFee+cumulativeFee, foo.BalanceOf(limitSingleReverseProtocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleReverseRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleReverseRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), limitSingleReverseProtocolFee))
	h.Eq(int64(0), foo.Allowance(lo.Address(), limitSingleReverseProtocolFee))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(limitSingleReverseFooPath))
	h.Eq(true, lo.GetOrder(state.orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(limitSingleReverseOwnerAddr, state.orderID)))
}

// Output:
// [SCENARIO] BAR to FOO stops at a finite price limit, then completes the residual with zero limit
// [SCENARIO] done
