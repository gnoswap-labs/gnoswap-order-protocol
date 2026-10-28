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
	protocolHalt "gno.land/r/gnoswap/halt/v1"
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
	aliceAddr       = testutils.TestAddress("partial-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("partial-keeper")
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
	lo.SetExecutionFeeRate(cross(cur), 50)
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
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)

	h.Eq(int64(400), firstInput)

	if firstFee <= 0 {
		panic("first partial fill must produce a fee")
	}

	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Eq(firstFee, lo.GetOrder(orderID).ExecutionFee())

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+firstFee {
		panic("protocol_fee must receive the first Limit execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 600)
	println("[INFO] first fill: input", firstInput, "router output", firstOutput, "fee", firstFee, "owner net", bar.BalanceOf(aliceAddr)-aliceBarBefore, "remaining input", lo.GetOrder(orderID).RemainingInput())

	testing.SetRealm(adminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 300, routeArr, "100")
	totalOutput := firstOutput + secondOutput
	totalFee := h.FeeFor(totalOutput, feeRate)
	secondFee := totalFee - firstFee

	h.Eq(int64(300), secondInput)

	if secondFee <= 0 {
		panic("halted partial fill must produce an incremental fee")
	}

	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(totalFee, lo.GetOrder(orderID).ExecutionFee())
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 300)
	h.Eq(int64(50), lo.GetOrder(orderID).ExecutionFeeRate())
	println("[INFO] repeated fill: cumulative input", lo.GetOrder(orderID).FilledInput(), "cumulative gross", totalOutput, "cumulative fee", totalFee, "pending execution fee", lo.GetPendingExecutionFeeAmount(barPath))

	testing.SetRealm(aliceRealm)

	orderSnapshot := *lo.GetOrder(orderID)
	refundIn := lo.CancelOrder(cross(cur), orderID)
	h.Eq(int64(300), refundIn)
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 700, 0)
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(int64(700), orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(int64(300), orderSnapshot.RemainingInput())
	h.Eq(totalOutput, orderSnapshot.GrossOutput())
	h.Eq(totalFee, orderSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	println("[RESULT] owner cancellation refunded:", refundIn, "live order indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "remaining input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore, "pending execution fee:", lo.GetPendingExecutionFeeAmount(barPath))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	testing.SetRealm(keeperRealm)

	protocolFeeAfterCancel := bar.BalanceOf(protocolFeeAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 100, routeArr, "100")
	})
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeAfterCancel, bar.BalanceOf(protocolFeeAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
}

// Output:
// [SCENARIO] Partial fills preserve cumulative fees and cancellation refunds only remaining input
// [INFO] first fill: input 400 router output 398 fee 1 owner net 397 remaining input 600
// [INFO] repeated fill: cumulative input 700 cumulative gross 696 cumulative fee 3 pending execution fee 2
// [RESULT] owner cancellation refunded: 300 live order indexes: 0 0 remaining input escrow: 0 pending execution fee: 2
