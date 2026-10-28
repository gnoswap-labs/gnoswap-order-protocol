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
	sharedFee500     uint32 = 500
	sharedFeeBps     int64  = 50
	sharedMaxApprove int64  = 9223372036854775806
	sharedFooPath           = "gno.land/r/onbloc/foo.FOO"
	sharedBarPath           = "gno.land/r/onbloc/bar.BAR"
)

var (
	sharedAdminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	sharedAdminRealm    = testing.NewUserRealm(sharedAdminAddr)
	sharedPoolAddr, _   = access.GetAddress(prbac.ROLE_POOL.String())
	sharedRouterAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	sharedProtocolAddr  = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	sharedAliceAddr     = testutils.TestAddress("alice-shared")
	sharedAliceRealm    = testing.NewUserRealm(sharedAliceAddr)
	sharedBobAddr       = testutils.TestAddress("bob-shared")
	sharedBobRealm      = testing.NewUserRealm(sharedBobAddr)
	sharedKeeperAddr    = testutils.TestAddress("keeper-shared")
	sharedKeeperRealm   = testing.NewUserRealm(sharedKeeperAddr)
)

func main(cur realm) {
	setupSharedPoolAndLiquidity(cur)

	route := sharedFooPath + ":" + sharedBarPath + ":500"

	testing.SetRealm(sharedAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, sharedKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeBps(cross(cur), sharedFeeBps)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	eq(uint64(0), router.GetSwapFee())
	eq(int64(0), lo.GetPendingProtocolFeeAmount(sharedBarPath))
	println("[SCENARIO] Shared BAR custody keeps one owner's pending Limit fee separate from another owner's principal")

	aliceFooBefore := foo.BalanceOf(sharedAliceAddr)
	aliceBarBefore := bar.BalanceOf(sharedAliceAddr)
	bobFooBefore := foo.BalanceOf(sharedBobAddr)
	bobBarBefore := bar.BalanceOf(sharedBobAddr)
	keeperFooBefore := foo.BalanceOf(sharedKeeperAddr)
	keeperBarBefore := bar.BalanceOf(sharedKeeperAddr)
	protocolFeeBarBefore := bar.BalanceOf(sharedProtocolAddr)
	protocolFeeAccountingBefore := sharedProtocolFeeAccounting(sharedBarPath)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	barEscrowBefore := bar.BalanceOf(lo.Address())

	testing.SetRealm(sharedAliceRealm)
	foo.Approve(cross(cur), lo.Address(), sharedMaxApprove)
	aliceOrderID := lo.CreateOrder(
		cross(cur), sharedFooPath, sharedBarPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	eq(fooEscrowBefore+1000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(sharedAdminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(sharedKeeperRealm)

	aliceFirstInput, aliceFirstOutput := lo.ExecuteOrder(cross(cur), aliceOrderID, 400, route, "100")
	eq(int64(400), aliceFirstInput)

	aliceFirstFee := sharedFeeFor(aliceFirstOutput, sharedFeeBps)
	sharedOK(aliceFirstFee > 0, "Alice partial fill must accrue a positive BAR fee")

	alicePartial := lo.GetOrder(aliceOrderID)
	eq(plimit.OrderStatusPartiallyFilled, alicePartial.Status(time.Now().Unix()))
	eq(int64(400), alicePartial.FilledInput())
	eq(int64(600), alicePartial.RemainingInput())
	eq(aliceFirstOutput, alicePartial.GrossOutput())
	eq(aliceFirstFee, alicePartial.ExecutionFee())
	eq(aliceBarBefore+aliceFirstOutput-aliceFirstFee, bar.BalanceOf(sharedAliceAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	eq(fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+aliceFirstFee, bar.BalanceOf(lo.Address()))
	eq(aliceFirstFee, lo.GetPendingProtocolFeeAmount(sharedBarPath))
	eq(protocolFeeBarBefore, bar.BalanceOf(sharedProtocolAddr))
	eq(protocolFeeAccountingBefore, sharedProtocolFeeAccounting(sharedBarPath))
	sharedAssertNoSpenderAllowances()
	println("[INFO] Alice partial fill: input", aliceFirstInput, "gross BAR", aliceFirstOutput, "Limit fee", aliceFirstFee, "pending BAR", lo.GetPendingProtocolFeeAmount(sharedBarPath), "remaining FOO", alicePartial.RemainingInput())

	alicePartialSnapshot := *alicePartial

	testing.SetRealm(sharedBobRealm)
	bar.Approve(cross(cur), lo.Address(), sharedMaxApprove)
	bobOrderID := lo.CreateOrder(
		cross(cur), sharedBarPath, sharedFooPath,
		900, 800, 0, time.Now().Unix()+3600,
	)

	eq(bobBarBefore-900, bar.BalanceOf(sharedBobAddr))
	eq(bobFooBefore, foo.BalanceOf(sharedBobAddr))
	eq(fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+aliceFirstFee+900, bar.BalanceOf(lo.Address()))
	eq(aliceFirstFee, lo.GetPendingProtocolFeeAmount(sharedBarPath))
	eq(2, lo.GetOrders().Size())
	eq(2, lo.GetOrdersByOwner().Size())
	eq(true, lo.GetOrders().Has(plimit.OrderKey(aliceOrderID)))
	eq(true, lo.GetOrders().Has(plimit.OrderKey(bobOrderID)))
	eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, aliceOrderID)))
	eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, bobOrderID)))

	testing.SetRealm(sharedBobRealm)

	bobRefund := lo.CancelOrder(cross(cur), bobOrderID)
	eq(int64(900), bobRefund)
	eq(bobBarBefore, bar.BalanceOf(sharedBobAddr))
	eq(bobFooBefore, foo.BalanceOf(sharedBobAddr))
	eq(fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore+aliceFirstFee, bar.BalanceOf(lo.Address()))
	eq(aliceFirstFee, lo.GetPendingProtocolFeeAmount(sharedBarPath))
	eq(aliceBarBefore+aliceFirstOutput-aliceFirstFee, bar.BalanceOf(sharedAliceAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	eq(1, lo.GetOrders().Size())
	eq(1, lo.GetOrdersByOwner().Size())
	eq(true, lo.GetOrders().Has(plimit.OrderKey(aliceOrderID)))
	eq(false, lo.GetOrders().Has(plimit.OrderKey(bobOrderID)))
	eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, aliceOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, bobOrderID)))
	aliceAfterBobCancel := lo.GetOrder(aliceOrderID)
	eq(alicePartialSnapshot.FilledInput(), aliceAfterBobCancel.FilledInput())
	eq(alicePartialSnapshot.RemainingInput(), aliceAfterBobCancel.RemainingInput())
	eq(alicePartialSnapshot.GrossOutput(), aliceAfterBobCancel.GrossOutput())
	eq(alicePartialSnapshot.ExecutionFee(), aliceAfterBobCancel.ExecutionFee())
	eq(protocolFeeBarBefore, bar.BalanceOf(sharedProtocolAddr))
	eq(protocolFeeAccountingBefore, sharedProtocolFeeAccounting(sharedBarPath))
	sharedAssertNoSpenderAllowances()
	println("[EXPECTED] Bob cancellation returned principal", bobRefund, "Alice pending BAR", lo.GetPendingProtocolFeeAmount(sharedBarPath), "Alice remaining FOO", aliceAfterBobCancel.RemainingInput(), "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	testing.SetRealm(sharedAdminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	testing.SetRealm(sharedKeeperRealm)

	aliceSecondInput, aliceSecondOutput := lo.ExecuteOrder(cross(cur), aliceOrderID, 600, route, "100")
	eq(int64(600), aliceSecondInput)

	aliceCumulativeGross := aliceFirstOutput + aliceSecondOutput
	aliceCumulativeFee := sharedFeeFor(aliceCumulativeGross, sharedFeeBps)
	aliceSecondFee := aliceCumulativeFee - aliceFirstFee
	sharedOK(aliceSecondFee > 0, "final fill must add an incremental BAR fee")
	eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	eq(aliceBarBefore+aliceCumulativeGross-aliceCumulativeFee, bar.BalanceOf(sharedAliceAddr))
	eq(bobBarBefore, bar.BalanceOf(sharedBobAddr))
	eq(bobFooBefore, foo.BalanceOf(sharedBobAddr))
	eq(keeperFooBefore, foo.BalanceOf(sharedKeeperAddr))
	eq(keeperBarBefore, bar.BalanceOf(sharedKeeperAddr))
	eq(protocolFeeAccountingBefore+aliceCumulativeFee, sharedProtocolFeeAccounting(sharedBarPath))
	eq(protocolFeeBarBefore+aliceCumulativeFee, bar.BalanceOf(sharedProtocolAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(sharedBarPath))
	eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(true, lo.GetOrder(aliceOrderID) == nil)
	eq(true, lo.GetOrder(bobOrderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(aliceOrderID)))
	eq(false, lo.GetOrders().Has(plimit.OrderKey(bobOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, aliceOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, bobOrderID)))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
	sharedAssertNoSpenderAllowances()
	println("[RESULT] Alice completed after Bob refund: cumulative gross BAR", aliceCumulativeGross, "cumulative fee", aliceCumulativeFee, "forwarded fee", sharedProtocolFeeAccounting(sharedBarPath)-protocolFeeAccountingBefore, "final FOO/BAR escrow deltas", foo.BalanceOf(lo.Address())-fooEscrowBefore, bar.BalanceOf(lo.Address())-barEscrowBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func setupSharedPoolAndLiquidity(cur realm) {
	testing.SetRealm(sharedAdminRealm)
	gns.Approve(cross(cur), sharedPoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), sharedBarPath, sharedFooPath, sharedFee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	sharedTokenFaucet(cur, sharedFooPath, sharedAliceAddr)
	sharedTokenFaucet(cur, sharedBarPath, sharedAliceAddr)
	sharedTokenFaucet(cur, sharedFooPath, sharedBobAddr)
	sharedTokenFaucet(cur, sharedBarPath, sharedBobAddr)

	testing.SetRealm(sharedAliceRealm)
	foo.Approve(cross(cur), sharedPoolAddr, sharedMaxApprove)
	bar.Approve(cross(cur), sharedPoolAddr, sharedMaxApprove)
	position.Mint(
		cross(cur), sharedBarPath, sharedFooPath, sharedFee500,
		-10000, 10000, "1000000", "1000000", "0", "0",
		time.Now().Unix()+3600, sharedAliceAddr, "",
	)
}

func sharedTokenFaucet(cur realm, tokenPath string, to address) {
	testing.SetRealm(sharedAdminRealm)

	const amount int64 = 5_000_000_000
	if tokenPath == sharedFooPath {
		foo.Transfer(cross(cur), to, amount)
	} else if tokenPath == sharedBarPath {
		bar.Transfer(cross(cur), to, amount)
	}
}

func sharedFeeFor(cumulativeOutput int64, executionFeeBps int64) int64 {
	return cumulativeOutput * executionFeeBps / 10000
}

func sharedProtocolFeeAccounting(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func sharedAssertNoSpenderAllowances() {
	eq(int64(0), foo.Allowance(lo.Address(), sharedRouterAddr))
	eq(int64(0), bar.Allowance(lo.Address(), sharedRouterAddr))
	eq(int64(0), foo.Allowance(lo.Address(), sharedProtocolAddr))
	eq(int64(0), bar.Allowance(lo.Address(), sharedProtocolAddr))
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func sharedOK(condition bool, message string) {
	if !condition {
		panic("assertion failed: " + message)
	}
}

// Output:
// [SCENARIO] Shared BAR custody keeps one owner's pending Limit fee separate from another owner's principal
// [INFO] Alice partial fill: input 400 gross BAR 398 Limit fee 1 pending BAR 1 remaining FOO 600
// [EXPECTED] Bob cancellation returned principal 900 Alice pending BAR 1 Alice remaining FOO 600 live indexes 1 1
// [RESULT] Alice completed after Bob refund: cumulative gross BAR 996 cumulative fee 4 forwarded fee 4 final FOO/BAR escrow deltas 0 0 live indexes 0 0
