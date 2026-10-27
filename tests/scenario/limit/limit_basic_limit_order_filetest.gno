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

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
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
	aliceAddr       = testutils.TestAddress("alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	bobAddr         = testutils.TestAddress("bob")
	bobRealm        = testing.NewUserRealm(bobAddr)
	keeperAddr      = testutils.TestAddress("keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	eq(uint64(1), orderID)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	createdOrder := lo.GetOrder(orderID)
	eq(int64(1000), createdOrder.AmountIn())
	eq(int64(900), createdOrder.MinAmountOut())
	eq(int64(0), createdOrder.SlippageBps())
	eq(fooPath, createdOrder.TokenIn())
	eq(barPath, createdOrder.TokenOut())
	eq(int64(50), createdOrder.FeeBps())
	eq(plimit.OrderStatusActive, createdOrder.Status())
	eq(true, createdOrder.IsActive(time.Now().Unix()))
	orderSnapshot := *createdOrder
	createdOrder.SetStatus(plimit.OrderStatusCancelled)
	eq(orderSnapshot, *lo.GetOrder(orderID))

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	returnedConfig.SetExecutionFeeBps(returnedConfig.ExecutionFeeBps() + 1)
	eq(configSnapshot, *lo.GetConfig())

	testing.SetRealm(bobRealm)
	aborts(cur, "", func() {
		lo.SetExecutionFeeBps(cross(cur), 25)
	})
	eq(int64(50), lo.GetConfig().ExecutionFeeBps())
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-017]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(keeperRealm)
	routeArr := fooPath + ":" + barPath + ":500"
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	eq(int64(400), firstInput)
	firstFee := feeFor(firstOutput, 50)
	if firstFee <= 0 {
		panic("first partial fill must produce a fee")
	}
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	eq(firstFee, lo.GetOrder(orderID).ExecutionFee())
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+firstFee {
		panic("protocol_fee must receive the first Limit execution fee")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))

	testing.SetRealm(adminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)

	testing.SetRealm(keeperRealm)
	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 300, routeArr, "100")
	eq(int64(300), secondInput)
	totalOutput := firstOutput + secondOutput
	totalFee := feeFor(totalOutput, 50)
	secondFee := totalFee - firstFee
	if secondFee <= 0 {
		panic("halted partial fill must produce an incremental fee")
	}
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(totalFee, lo.GetOrder(orderID).ExecutionFee())
	eq(secondFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+300, foo.BalanceOf(lo.Address()))
	eq(int64(50), lo.GetOrder(orderID).FeeBps())

	testing.SetRealm(aliceRealm)
	refundIn := lo.CancelOrder(cross(cur), orderID)
	eq(int64(300), refundIn)
	eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(secondFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	order := lo.GetOrder(orderID)
	eq(plimit.OrderStatusCancelled, order.Status())
	eq(int64(700), order.FilledInput())
	eq(int64(300), order.RefundedInput())
	eq(int64(0), order.RemainingInput())
	eq(totalOutput, order.GrossOutput())
	eq(totalFee, order.ExecutionFee())
	ownerOrders := lo.GetOrdersByOwner()
	eq(orderID, ownerOrders.Get(plimit.OwnerOrderKey(aliceAddr, orderID)).(uint64))
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-019]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(secondFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	testing.SetRealm(adminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	lo.SetExecutionFeeBps(cross(cur), 0)

	testing.SetRealm(aliceRealm)
	aliceFooBeforeZeroFeeOrder := foo.BalanceOf(aliceAddr)
	aliceBarBeforeZeroFeeOrder := bar.BalanceOf(aliceAddr)
	zeroFeeInputEscrowBefore := foo.BalanceOf(lo.Address())
	zeroFeeOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)
	eq(uint64(2), zeroFeeOrderID)
	eq(int64(0), lo.GetOrder(zeroFeeOrderID).FeeBps())
	eq(int64(50), lo.GetOrder(orderID).FeeBps())
	eq(aliceFooBeforeZeroFeeOrder-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBeforeZeroFeeOrder, bar.BalanceOf(aliceAddr))
	eq(zeroFeeInputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	eq(secondFee, lo.GetPendingProtocolFeeAmount(barPath))

	testing.SetRealm(keeperRealm)
	protocolFeeBarBeforeFlush := bar.BalanceOf(protocolFeeAddr)
	pendingBeforeFlush := lo.GetPendingProtocolFeeAmount(barPath)
	eq(secondFee, pendingBeforeFlush)
	zeroFeeInput, zeroFeeOutput := lo.ExecuteOrder(cross(cur), zeroFeeOrderID, 1000, routeArr, "100")
	eq(int64(1000), zeroFeeInput)
	eq(aliceFooBeforeZeroFeeOrder-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBeforeZeroFeeOrder+zeroFeeOutput, bar.BalanceOf(aliceAddr))
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBeforeFlush+pendingBeforeFlush {
		panic("protocol_fee must receive the pending Limit execution fee")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(zeroFeeInputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(plimit.OrderStatusExecuted, lo.GetOrder(zeroFeeOrderID).Status())
	eq(zeroFeeOutput, lo.GetOrder(zeroFeeOrderID).GrossOutput())
	eq(int64(0), lo.GetOrder(zeroFeeOrderID).ExecutionFee())
	eq(totalOutput, lo.GetOrder(orderID).GrossOutput())
	eq(totalFee, lo.GetOrder(orderID).ExecutionFee())
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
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
		aliceAddr,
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
