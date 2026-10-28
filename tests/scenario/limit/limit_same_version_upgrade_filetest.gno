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
	aliceAddr       = testutils.TestAddress("upgrade-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("upgrade-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 30)
	println("[SCENARIO] Same-version implementation upgrade preserves partially filled order state")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)

	h.Eq(int64(400), firstInput)
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+firstFee {
		panic("protocol_fee must receive the order's partial execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	oldPartial := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, oldPartial.Status(time.Now().Unix()))
	h.Eq(int64(400), oldPartial.FilledInput())
	h.Eq(int64(600), oldPartial.RemainingInput())
	h.Eq(firstOutput, oldPartial.GrossOutput())
	h.Eq(firstFee, oldPartial.ExecutionFee())
	println("[INFO] before upgrade: input", firstInput, "gross output", firstOutput, "fee", firstFee, "remaining", oldPartial.RemainingInput())

	testing.SetRealm(adminRealm)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	h.Eq(int64(30), lo.GetConfig().ExecutionFeeRate())
	upgradedOrder := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, upgradedOrder.Status(time.Now().Unix()))
	h.Eq(int64(400), upgradedOrder.FilledInput())
	h.Eq(int64(600), upgradedOrder.RemainingInput())
	h.Eq(int64(30), upgradedOrder.ExecutionFeeRate())
	h.Eq(firstOutput, upgradedOrder.GrossOutput())
	h.Eq(firstFee, upgradedOrder.ExecutionFee())
	partialSnapshot := *upgradedOrder
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(orderID, orders.Get(plimit.OrderKey(orderID)).(*plimit.Order).ID())
	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	println("[EXPECTED] same-version upgrade retained order", orderID, "status", upgradedOrder.Status(time.Now().Unix()), "filled", upgradedOrder.FilledInput(), "remaining", upgradedOrder.RemainingInput(), "live indexes", orders.Size(), ownerOrders.Size())

	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 600, routeArr, "100")
	totalGross := firstOutput + secondOutput
	totalFee := h.FeeFor(totalGross, upgradedOrder.ExecutionFeeRate())

	h.Eq(int64(600), secondInput)
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalGross-totalFee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+totalFee {
		panic("protocol_fee must receive the cumulative execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(int64(400), partialSnapshot.FilledInput())
	h.Eq(int64(600), partialSnapshot.RemainingInput())
	h.Eq(firstOutput, partialSnapshot.GrossOutput())
	h.Eq(firstFee, partialSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	println("[RESULT] post-upgrade completion: cumulative gross", totalGross, "fee", totalFee, "owner net delta", bar.BalanceOf(aliceAddr)-aliceBarBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

// Output:
// [SCENARIO] Same-version implementation upgrade preserves partially filled order state
// [INFO] before upgrade: input 400 gross output 398 fee 1 remaining 600
// [EXPECTED] same-version upgrade retained order 1 status PARTIALLY_FILLED filled 400 remaining 600 live indexes 1 1
// [RESULT] post-upgrade completion: cumulative gross 996 fee 2 owner net delta 994 live indexes 0 0
