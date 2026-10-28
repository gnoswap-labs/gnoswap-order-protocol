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
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	donationFee500           uint32 = 500
	donationExecutionFeeRate int64  = 50
	donationMaxApprove       int64  = 9223372036854775806
	donationFooAmount        int64  = 777
	donationBarAmount        int64  = 888
	donationFooPath                 = "gno.land/r/onbloc/foo.FOO"
	donationBarPath                 = "gno.land/r/onbloc/bar.BAR"
)

var (
	donationAdminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	donationAdminRealm    = testing.NewUserRealm(donationAdminAddr)
	donationRouterAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	donationProtocolAddr  = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	donationAliceAddr     = testutils.TestAddress("donation-alice")
	donationAliceRealm    = testing.NewUserRealm(donationAliceAddr)
	donationKeeperAddr    = testutils.TestAddress("donation-keeper")
	donationKeeperRealm   = testing.NewUserRealm(donationKeeperAddr)
)

func main(cur realm) {
	testing.SetRealm(donationAdminRealm)
	h.CreatePool(0, cur, donationFee500)
	h.Fund(0, cur, donationFooPath, donationAliceAddr, 5_000_000_000)
	h.Fund(0, cur, donationBarPath, donationAliceAddr, 5_000_000_000)
	testing.SetRealm(donationAliceRealm)
	h.Mint(0, cur, donationFee500, "1000000")

	forwardRoute := donationFooPath + ":" + donationBarPath + ":500"
	reverseRoute := donationBarPath + ":" + donationFooPath + ":500"

	testing.SetRealm(donationAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, donationKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), donationExecutionFeeRate)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationFooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationBarPath))

	fooEscrowBefore := foo.BalanceOf(lo.Address())
	barEscrowBefore := bar.BalanceOf(lo.Address())
	aliceFooBefore := foo.BalanceOf(donationAliceAddr)
	aliceBarBefore := bar.BalanceOf(donationAliceAddr)
	protocolFeeFooBefore := foo.BalanceOf(donationProtocolAddr)
	protocolFeeBarBefore := bar.BalanceOf(donationProtocolAddr)
	fooFeeAccountingBefore := donationProtocolFeeAccounting(donationFooPath)
	barFeeAccountingBefore := donationProtocolFeeAccounting(donationBarPath)

	// These transfers are unrelated to any order; trading must preserve them.
	foo.Transfer(cross(cur), lo.Address(), donationFooAmount)
	bar.Transfer(cross(cur), lo.Address(), donationBarAmount)
	h.Eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	println("[SCENARIO] Unrelated FOO/BAR donations remain in Limit custody through partial cancellation and a full fill")
	println("[INFO] direct proxy donations: FOO", donationFooAmount, "BAR", donationBarAmount)

	testing.SetRealm(donationAliceRealm)
	foo.Approve(cross(cur), lo.Address(), donationMaxApprove)
	firstOrderID := lo.CreateOrder(
		cross(cur), donationFooPath, donationBarPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	h.Eq(aliceFooBefore-1000, foo.BalanceOf(donationAliceAddr))
	h.Eq(fooEscrowBefore+donationFooAmount+1000, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))

	testing.SetRealm(donationKeeperRealm)

	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), firstOrderID, 400, forwardRoute, "100")
	h.Eq(int64(400), firstInput)

	firstFee := h.FeeFor(firstOutput, donationExecutionFeeRate)
	h.Ok(firstFee > 0, "partial fill must charge a positive Limit execution fee from actual output")
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(donationAliceAddr))
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(donationAliceAddr))
	h.Eq(fooEscrowBefore+donationFooAmount+600, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationBarPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationFooPath))
	h.Eq(barFeeAccountingBefore+firstFee, donationProtocolFeeAccounting(donationBarPath))
	h.Eq(fooFeeAccountingBefore, donationProtocolFeeAccounting(donationFooPath))
	h.Eq(protocolFeeBarBefore+firstFee, bar.BalanceOf(donationProtocolAddr))
	h.Eq(protocolFeeFooBefore, foo.BalanceOf(donationProtocolAddr))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(firstOrderID).Status(time.Now().Unix()))
	h.Eq(int64(600), lo.GetOrder(firstOrderID).RemainingInput())
	donationAssertNoSpenderAllowances()
	println("[INFO] partial fill before cancellation: input", firstInput, "gross BAR", firstOutput, "fee", firstFee, "owner BAR net", bar.BalanceOf(donationAliceAddr)-aliceBarBefore, "donated FOO/BAR retained", foo.BalanceOf(lo.Address())-fooEscrowBefore-600, bar.BalanceOf(lo.Address())-barEscrowBefore)

	testing.SetRealm(donationAliceRealm)

	refund := lo.CancelOrder(cross(cur), firstOrderID)
	h.Eq(int64(600), refund)
	h.Eq(aliceFooBefore-400, foo.BalanceOf(donationAliceAddr))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(donationAliceAddr))
	h.Eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	h.Eq(barFeeAccountingBefore+firstFee, donationProtocolFeeAccounting(donationBarPath))
	h.Eq(true, lo.GetOrder(firstOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, firstOrderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	donationAssertNoSpenderAllowances()
	println("[EXPECTED] partial order cancellation refunded only remaining FOO", refund, "donated FOO/BAR still held", foo.BalanceOf(lo.Address())-fooEscrowBefore, bar.BalanceOf(lo.Address())-barEscrowBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	aliceFooBeforeFull := foo.BalanceOf(donationAliceAddr)
	aliceBarBeforeFull := bar.BalanceOf(donationAliceAddr)

	testing.SetRealm(donationAliceRealm)
	bar.Approve(cross(cur), lo.Address(), donationMaxApprove)
	fullOrderID := lo.CreateOrder(
		cross(cur), donationBarPath, donationFooPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	h.Eq(aliceBarBeforeFull-1000, bar.BalanceOf(donationAliceAddr))
	h.Eq(aliceFooBeforeFull, foo.BalanceOf(donationAliceAddr))
	h.Eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+donationBarAmount+1000, bar.BalanceOf(lo.Address()))

	testing.SetRealm(donationKeeperRealm)

	fullInput, fullOutput := lo.ExecuteOrder(cross(cur), fullOrderID, 1000, reverseRoute, "100")
	h.Eq(int64(1000), fullInput)

	fullFee := h.FeeFor(fullOutput, donationExecutionFeeRate)
	h.Ok(fullFee > 0, "full fill must charge a positive Limit execution fee from actual output")
	h.Eq(aliceFooBeforeFull+fullOutput-fullFee, foo.BalanceOf(donationAliceAddr))
	h.Eq(aliceBarBeforeFull-1000, bar.BalanceOf(donationAliceAddr))
	h.Eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationFooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationBarPath))
	h.Eq(fooFeeAccountingBefore+fullFee, donationProtocolFeeAccounting(donationFooPath))
	h.Eq(barFeeAccountingBefore+firstFee, donationProtocolFeeAccounting(donationBarPath))
	h.Eq(protocolFeeFooBefore+fullFee, foo.BalanceOf(donationProtocolAddr))
	h.Eq(protocolFeeBarBefore+firstFee, bar.BalanceOf(donationProtocolAddr))
	h.Eq(true, lo.GetOrder(fullOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(fullOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, fullOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, firstOrderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	donationAssertNoSpenderAllowances()
	println("[INFO] full reverse fill: input", fullInput, "gross FOO", fullOutput, "fee", fullFee, "owner FOO net", foo.BalanceOf(donationAliceAddr)-aliceFooBeforeFull, "donations retained FOO/BAR", foo.BalanceOf(lo.Address())-fooEscrowBefore, bar.BalanceOf(lo.Address())-barEscrowBefore)
	println("[RESULT] proxy donations unchanged after both settlements: FOO", foo.BalanceOf(lo.Address())-fooEscrowBefore, "BAR", bar.BalanceOf(lo.Address())-barEscrowBefore, "execution fees from actual outputs", firstFee, fullFee, "pending FOO/BAR", lo.GetPendingExecutionFeeAmount(donationFooPath), lo.GetPendingExecutionFeeAmount(donationBarPath), "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func donationProtocolFeeAccounting(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func donationAssertNoSpenderAllowances() {
	h.Eq(int64(0), foo.Allowance(lo.Address(), donationRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), donationRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), donationProtocolAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), donationProtocolAddr))
}

// Output:
// [SCENARIO] Unrelated FOO/BAR donations remain in Limit custody through partial cancellation and a full fill
// [INFO] direct proxy donations: FOO 777 BAR 888
// [INFO] partial fill before cancellation: input 400 gross BAR 398 fee 1 owner BAR net 397 donated FOO/BAR retained 777 888
// [EXPECTED] partial order cancellation refunded only remaining FOO 600 donated FOO/BAR still held 777 888 live indexes 0 0
// [INFO] full reverse fill: input 1000 gross FOO 996 fee 4 owner FOO net 992 donations retained FOO/BAR 777 888
// [RESULT] proxy donations unchanged after both settlements: FOO 777 BAR 888 execution fees from actual outputs 1 4 pending FOO/BAR 0 0 live indexes 0 0
