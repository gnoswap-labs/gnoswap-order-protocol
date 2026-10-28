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
	aliceAddr       = testutils.TestAddress("partial-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("partial-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] Partial fills preserve cumulative fees and cancellation refunds only remaining input")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	firstFee := feeFor(firstOutput, 50)

	eq(int64(400), firstInput)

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
	println("[INFO] first fill: input", firstInput, "router output", firstOutput, "fee", firstFee, "owner net", bar.BalanceOf(aliceAddr)-aliceBarBefore, "remaining input", lo.GetOrder(orderID).RemainingInput())

	testing.SetRealm(adminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 300, routeArr, "100")
	totalOutput := firstOutput + secondOutput
	totalFee := feeFor(totalOutput, 50)
	secondFee := totalFee - firstFee

	eq(int64(300), secondInput)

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
	eq(int64(50), lo.GetOrder(orderID).ExecutionFeeBps())
	println("[INFO] repeated fill: cumulative input", lo.GetOrder(orderID).FilledInput(), "cumulative gross", totalOutput, "cumulative fee", totalFee, "pending protocol fee", lo.GetPendingProtocolFeeAmount(barPath))

	testing.SetRealm(aliceRealm)

	orderSnapshot := *lo.GetOrder(orderID)
	refundIn := lo.CancelOrder(cross(cur), orderID)
	eq(int64(300), refundIn)
	eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(secondFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(int64(700), orderSnapshot.FilledInput())
	eq(int64(0), orderSnapshot.RefundedInput())
	eq(int64(300), orderSnapshot.RemainingInput())
	eq(totalOutput, orderSnapshot.GrossOutput())
	eq(totalFee, orderSnapshot.ExecutionFee())
	eq(true, lo.GetOrder(orderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	println("[RESULT] owner cancellation refunded:", refundIn, "live order indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "remaining input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore, "pending protocol fee:", lo.GetPendingProtocolFeeAmount(barPath))

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(true, lo.GetOrder(orderID) == nil)
	eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(secondFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	testing.SetRealm(keeperRealm)

	protocolFeeAfterCancel := bar.BalanceOf(protocolFeeAddr)

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 100, routeArr, "100")
	})
	eq(true, lo.GetOrder(orderID) == nil)
	eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(protocolFeeAfterCancel, bar.BalanceOf(protocolFeeAddr))
	eq(secondFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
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

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

// Output:
// [SCENARIO] Partial fills preserve cumulative fees and cancellation refunds only remaining input
// [INFO] first fill: input 400 router output 398 fee 1 owner net 397 remaining input 600
// [INFO] repeated fill: cumulative input 700 cumulative gross 696 cumulative fee 3 pending protocol fee 2
// [RESULT] owner cancellation refunded: 300 live order indexes: 0 0 remaining input escrow: 0 pending protocol fee: 2
