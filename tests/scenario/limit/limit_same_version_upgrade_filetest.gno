// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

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

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr       = testutils.TestAddress("upgrade-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("upgrade-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeBps(cross(cur), 30)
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
	eq(uint64(1), orderID)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	firstFee := feeFor(firstOutput, 30)

	eq(int64(400), firstInput)
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+firstFee {
		panic("protocol_fee must receive the order's partial execution fee")
	}

	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	oldPartial := lo.GetOrder(orderID)
	eq(plimit.OrderStatusPartiallyFilled, oldPartial.Status(time.Now().Unix()))
	eq(int64(400), oldPartial.FilledInput())
	eq(int64(600), oldPartial.RemainingInput())
	eq(firstOutput, oldPartial.GrossOutput())
	eq(firstFee, oldPartial.ExecutionFee())
	println("[INFO] before upgrade: input", firstInput, "gross output", firstOutput, "fee", firstFee, "remaining", oldPartial.RemainingInput())

	testing.SetRealm(adminRealm)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	eq(int64(30), lo.GetConfig().ExecutionFeeBps())
	upgradedOrder := lo.GetOrder(orderID)
	eq(plimit.OrderStatusPartiallyFilled, upgradedOrder.Status(time.Now().Unix()))
	eq(int64(400), upgradedOrder.FilledInput())
	eq(int64(600), upgradedOrder.RemainingInput())
	eq(int64(30), upgradedOrder.ExecutionFeeBps())
	eq(firstOutput, upgradedOrder.GrossOutput())
	eq(firstFee, upgradedOrder.ExecutionFee())
	partialSnapshot := *upgradedOrder
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	eq(orderID, orders.Get(plimit.OrderKey(orderID)).(*plimit.Order).ID())
	eq(1, orders.Size())
	eq(1, ownerOrders.Size())
	println("[EXPECTED] same-version upgrade retained order", orderID, "status", upgradedOrder.Status(time.Now().Unix()), "filled", upgradedOrder.FilledInput(), "remaining", upgradedOrder.RemainingInput(), "live indexes", orders.Size(), ownerOrders.Size())

	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 600, routeArr, "100")
	totalGross := firstOutput + secondOutput
	totalFee := feeFor(totalGross, 30)

	eq(int64(600), secondInput)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+totalGross-totalFee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+totalFee {
		panic("protocol_fee must receive the cumulative execution fee")
	}

	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(int64(400), partialSnapshot.FilledInput())
	eq(int64(600), partialSnapshot.RemainingInput())
	eq(firstOutput, partialSnapshot.GrossOutput())
	eq(firstFee, partialSnapshot.ExecutionFee())
	eq(true, lo.GetOrder(orderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	println("[RESULT] post-upgrade completion: cumulative gross", totalGross, "fee", totalFee, "owner net delta", bar.BalanceOf(aliceAddr)-aliceBarBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(cross(cur), barPath, fooPath, fee500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, aliceAddr, "")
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

func feeFor(cumulativeOutput int64, executionFeeBps int64) int64 {
	return cumulativeOutput * executionFeeBps / 10000
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Same-version implementation upgrade preserves partially filled order state
// [INFO] before upgrade: input 400 gross output 398 fee 1 remaining 600
// [EXPECTED] same-version upgrade retained order 1 status PARTIALLY_FILLED filled 400 remaining 600 live indexes 1 1
// [RESULT] post-upgrade completion: cumulative gross 996 fee 2 owner net delta 994 live indexes 0 0
