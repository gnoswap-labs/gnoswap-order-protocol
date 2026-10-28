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
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	donationFee500     uint32 = 500
	donationFeeBps     int64  = 50
	donationMaxApprove int64  = 9223372036854775806
	donationFooAmount  int64  = 777
	donationBarAmount  int64  = 888
	donationFooPath           = "gno.land/r/onbloc/foo.FOO"
	donationBarPath           = "gno.land/r/onbloc/bar.BAR"
)

var (
	donationAdminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	donationAdminRealm    = testing.NewUserRealm(donationAdminAddr)
	donationPoolAddr, _   = access.GetAddress(prbac.ROLE_POOL.String())
	donationRouterAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	donationProtocolAddr  = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	donationAliceAddr     = testutils.TestAddress("donation-alice")
	donationAliceRealm    = testing.NewUserRealm(donationAliceAddr)
	donationKeeperAddr    = testutils.TestAddress("donation-keeper")
	donationKeeperRealm   = testing.NewUserRealm(donationKeeperAddr)
)

func main(cur realm) {
	setupDonationPoolAndLiquidity(cur)

	forwardRoute := donationFooPath + ":" + donationBarPath + ":500"
	reverseRoute := donationBarPath + ":" + donationFooPath + ":500"

	testing.SetRealm(donationAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, donationKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeBps(cross(cur), donationFeeBps)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	eq(uint64(0), router.GetSwapFee())
	eq(int64(0), lo.GetPendingProtocolFeeAmount(donationFooPath))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(donationBarPath))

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
	eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	println("[SCENARIO] Unrelated FOO/BAR donations remain in Limit custody through partial cancellation and a full fill")
	println("[INFO] direct proxy donations: FOO", donationFooAmount, "BAR", donationBarAmount)

	testing.SetRealm(donationAliceRealm)
	foo.Approve(cross(cur), lo.Address(), donationMaxApprove)
	firstOrderID := lo.CreateOrder(
		cross(cur), donationFooPath, donationBarPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	eq(aliceFooBefore-1000, foo.BalanceOf(donationAliceAddr))
	eq(fooEscrowBefore+donationFooAmount+1000, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))

	testing.SetRealm(donationKeeperRealm)

	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), firstOrderID, 400, forwardRoute, "100")
	eq(int64(400), firstInput)

	firstFee := donationFeeFor(firstOutput, donationFeeBps)
	donationOK(firstFee > 0, "partial fill must charge a positive Limit fee from actual output")
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(donationAliceAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(donationAliceAddr))
	eq(fooEscrowBefore+donationFooAmount+600, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(donationBarPath))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(donationFooPath))
	eq(barFeeAccountingBefore+firstFee, donationProtocolFeeAccounting(donationBarPath))
	eq(fooFeeAccountingBefore, donationProtocolFeeAccounting(donationFooPath))
	eq(protocolFeeBarBefore+firstFee, bar.BalanceOf(donationProtocolAddr))
	eq(protocolFeeFooBefore, foo.BalanceOf(donationProtocolAddr))
	eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(firstOrderID).Status(time.Now().Unix()))
	eq(int64(600), lo.GetOrder(firstOrderID).RemainingInput())
	donationAssertNoSpenderAllowances()
	println("[INFO] partial fill before cancellation: input", firstInput, "gross BAR", firstOutput, "fee", firstFee, "owner BAR net", bar.BalanceOf(donationAliceAddr)-aliceBarBefore, "donated FOO/BAR retained", foo.BalanceOf(lo.Address())-fooEscrowBefore-600, bar.BalanceOf(lo.Address())-barEscrowBefore)

	testing.SetRealm(donationAliceRealm)

	refund := lo.CancelOrder(cross(cur), firstOrderID)
	eq(int64(600), refund)
	eq(aliceFooBefore-400, foo.BalanceOf(donationAliceAddr))
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(donationAliceAddr))
	eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	eq(barFeeAccountingBefore+firstFee, donationProtocolFeeAccounting(donationBarPath))
	eq(true, lo.GetOrder(firstOrderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, firstOrderID)))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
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

	eq(aliceBarBeforeFull-1000, bar.BalanceOf(donationAliceAddr))
	eq(aliceFooBeforeFull, foo.BalanceOf(donationAliceAddr))
	eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+donationBarAmount+1000, bar.BalanceOf(lo.Address()))

	testing.SetRealm(donationKeeperRealm)

	fullInput, fullOutput := lo.ExecuteOrder(cross(cur), fullOrderID, 1000, reverseRoute, "100")
	eq(int64(1000), fullInput)

	fullFee := donationFeeFor(fullOutput, donationFeeBps)
	donationOK(fullFee > 0, "full fill must charge a positive Limit fee from actual output")
	eq(aliceFooBeforeFull+fullOutput-fullFee, foo.BalanceOf(donationAliceAddr))
	eq(aliceBarBeforeFull-1000, bar.BalanceOf(donationAliceAddr))
	eq(fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(donationFooPath))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(donationBarPath))
	eq(fooFeeAccountingBefore+fullFee, donationProtocolFeeAccounting(donationFooPath))
	eq(barFeeAccountingBefore+firstFee, donationProtocolFeeAccounting(donationBarPath))
	eq(protocolFeeFooBefore+fullFee, foo.BalanceOf(donationProtocolAddr))
	eq(protocolFeeBarBefore+firstFee, bar.BalanceOf(donationProtocolAddr))
	eq(true, lo.GetOrder(fullOrderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(fullOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, fullOrderID)))
	eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, firstOrderID)))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
	donationAssertNoSpenderAllowances()
	println("[INFO] full reverse fill: input", fullInput, "gross FOO", fullOutput, "fee", fullFee, "owner FOO net", foo.BalanceOf(donationAliceAddr)-aliceFooBeforeFull, "donations retained FOO/BAR", foo.BalanceOf(lo.Address())-fooEscrowBefore, bar.BalanceOf(lo.Address())-barEscrowBefore)
	println("[RESULT] proxy donations unchanged after both settlements: FOO", foo.BalanceOf(lo.Address())-fooEscrowBefore, "BAR", bar.BalanceOf(lo.Address())-barEscrowBefore, "fees from actual outputs", firstFee, fullFee, "pending FOO/BAR", lo.GetPendingProtocolFeeAmount(donationFooPath), lo.GetPendingProtocolFeeAmount(donationBarPath), "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func setupDonationPoolAndLiquidity(cur realm) {
	testing.SetRealm(donationAdminRealm)
	gns.Approve(cross(cur), donationPoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), donationBarPath, donationFooPath, donationFee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	donationTokenFaucet(cur, donationFooPath, donationAliceAddr)
	donationTokenFaucet(cur, donationBarPath, donationAliceAddr)

	testing.SetRealm(donationAliceRealm)
	foo.Approve(cross(cur), donationPoolAddr, donationMaxApprove)
	bar.Approve(cross(cur), donationPoolAddr, donationMaxApprove)
	position.Mint(
		cross(cur), donationBarPath, donationFooPath, donationFee500,
		-10000, 10000, "1000000", "1000000", "0", "0",
		time.Now().Unix()+3600, donationAliceAddr, "",
	)
}

func donationTokenFaucet(cur realm, tokenPath string, to address) {
	testing.SetRealm(donationAdminRealm)

	const amount int64 = 5_000_000_000
	if tokenPath == donationFooPath {
		foo.Transfer(cross(cur), to, amount)
	} else if tokenPath == donationBarPath {
		bar.Transfer(cross(cur), to, amount)
	}
}

func donationFeeFor(cumulativeOutput int64, executionFeeBps int64) int64 {
	return cumulativeOutput * executionFeeBps / 10000
}

func donationProtocolFeeAccounting(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func donationAssertNoSpenderAllowances() {
	eq(int64(0), foo.Allowance(lo.Address(), donationRouterAddr))
	eq(int64(0), bar.Allowance(lo.Address(), donationRouterAddr))
	eq(int64(0), foo.Allowance(lo.Address(), donationProtocolAddr))
	eq(int64(0), bar.Allowance(lo.Address(), donationProtocolAddr))
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func donationOK(condition bool, message string) {
	if !condition {
		panic("assertion failed: " + message)
	}
}

// Output:
// [SCENARIO] Unrelated FOO/BAR donations remain in Limit custody through partial cancellation and a full fill
// [INFO] direct proxy donations: FOO 777 BAR 888
// [INFO] partial fill before cancellation: input 400 gross BAR 398 fee 1 owner BAR net 397 donated FOO/BAR retained 777 888
// [EXPECTED] partial order cancellation refunded only remaining FOO 600 donated FOO/BAR still held 777 888 live indexes 0 0
// [INFO] full reverse fill: input 1000 gross FOO 996 fee 4 owner FOO net 992 donations retained FOO/BAR 777 888
// [RESULT] proxy donations unchanged after both settlements: FOO 777 BAR 888 fees from actual outputs 1 4 pending FOO/BAR 0 0 live indexes 0 0
