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
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/router"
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
	aliceAddr       = testutils.TestAddress("pending-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("pending-keeper")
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
	router.SetSwapFee(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	lo.SetExecutionFeeRate(cross(cur), 50)
	println("[SCENARIO] Pending execution fees survive order deletion and flush exactly once on a later fill")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	firstOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), firstOrderID)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(firstOrderID).ExecutionFeeRate()
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), firstOrderID, 400, routeArr, "100")
	firstFee := h.FeeFor(firstOutput, feeRate)

	h.Eq(int64(400), firstInput)
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	println("[INFO] halted fee accrual: input", firstInput, "gross output", firstOutput, "pending execution fee", firstFee, "order remaining", lo.GetOrder(firstOrderID).RemainingInput())

	testing.SetRealm(aliceRealm)

	refundIn := lo.CancelOrder(cross(cur), firstOrderID)
	h.Eq(int64(600), refundIn)
	h.Eq(true, lo.GetOrder(firstOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, firstOrderID)))
	h.Eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	println("[EXPECTED] deleted order left pending execution fee:", lo.GetPendingExecutionFeeAmount(barPath), "owner refund:", refundIn, "input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore)

	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeRate(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	testing.SetRealm(aliceRealm)

	secondOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(2), secondOrderID)
	h.Eq(int64(0), lo.GetOrder(secondOrderID).ExecutionFeeRate())
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	testing.SetRealm(keeperRealm)

	protocolFeeBarBeforeFlush := bar.BalanceOf(protocolFeeAddr)
	pendingBeforeFlush := lo.GetPendingExecutionFeeAmount(barPath)
	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), secondOrderID, 1000, routeArr, "100")
	h.Eq(int64(1000), secondInput)
	h.Eq(aliceFooBefore-1400, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+firstOutput-firstFee+secondOutput, bar.BalanceOf(aliceAddr))
	h.Eq(pendingBeforeFlush, bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush)
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(secondOrderID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	println("[RESULT] flushed pending execution fee:", pendingBeforeFlush, "protocol-fee delta:", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush, "pending:", lo.GetPendingExecutionFeeAmount(barPath), "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

// Output:
// [SCENARIO] Pending execution fees survive order deletion and flush exactly once on a later fill
// [INFO] halted fee accrual: input 400 gross output 398 pending execution fee 1 order remaining 600
// [EXPECTED] deleted order left pending execution fee: 1 owner refund: 600 input escrow: 0
// [RESULT] flushed pending execution fee: 1 protocol-fee delta: 1 pending: 0 live indexes: 0 0
