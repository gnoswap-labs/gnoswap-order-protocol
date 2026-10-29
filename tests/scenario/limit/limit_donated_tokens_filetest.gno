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
	h.PrintConfig()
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
	println("[SCENARIO] 1. Direct FOO/BAR donations enter custody outside order principal")
	h.Info("direct proxy donations", "FOO", foo.BalanceOf(lo.Address())-fooEscrowBefore,
		"BAR", bar.BalanceOf(lo.Address())-barEscrowBefore)
	h.PrintEscrow()

	println("[SCENARIO] 2. A partial fill pays only its measured output fee and leaves donations untouched")
	testing.SetRealm(donationAliceRealm)
	foo.Approve(cross(cur), lo.Address(), donationMaxApprove)
	firstOrderID := lo.CreateOrder(
		cross(cur), donationFooPath, donationBarPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	h.Eq(aliceFooBefore-1000, foo.BalanceOf(donationAliceAddr))
	h.Eq(fooEscrowBefore+donationFooAmount+1000, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	h.PrintOrder(firstOrderID)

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
	h.Info("partial fill before cancellation", "id", firstOrderID, "input", firstInput,
		"grossBAR", firstOutput, "fee", firstFee, "ownerNetBAR", bar.BalanceOf(donationAliceAddr)-aliceBarBefore,
		"remaining", lo.GetOrder(firstOrderID).RemainingInput(),
		"donatedFOO", foo.BalanceOf(lo.Address())-fooEscrowBefore-600,
		"donatedBAR", bar.BalanceOf(lo.Address())-barEscrowBefore)
	h.PrintOrder(firstOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 3. Cancelling the partial order refunds only its remaining FOO")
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
	h.Info("partial cancellation", "id", firstOrderID, "refund", refund,
		"donatedFOO", foo.BalanceOf(lo.Address())-fooEscrowBefore,
		"donatedBAR", bar.BalanceOf(lo.Address())-barEscrowBefore,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(firstOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 4. A full reverse fill leaves the unrelated donations in custody")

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
	h.PrintOrder(fullOrderID)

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
	h.Info("full reverse fill", "id", fullOrderID, "input", fullInput, "grossFOO", fullOutput,
		"fee", fullFee, "ownerNetFOO", foo.BalanceOf(donationAliceAddr)-aliceFooBeforeFull,
		"donatedFOO", foo.BalanceOf(lo.Address())-fooEscrowBefore,
		"donatedBAR", bar.BalanceOf(lo.Address())-barEscrowBefore)
	h.PrintOrder(fullOrderID)
	h.PrintEscrow()
	h.Info("donations remain after both settlements", "FOO", foo.BalanceOf(lo.Address())-fooEscrowBefore,
		"BAR", bar.BalanceOf(lo.Address())-barEscrowBefore, "firstExecutionFee", firstFee,
		"fullExecutionFee", fullFee, "pendingFeeFOO", lo.GetPendingExecutionFeeAmount(donationFooPath),
		"pendingFeeBAR", lo.GetPendingExecutionFeeAmount(donationBarPath),
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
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
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. Direct FOO/BAR donations enter custody outside order principal
// [INFO] direct proxy donations FOO=777 BAR=888
// [INFO] escrow FOO=777 BAR=888 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. A partial fill pays only its measured output fee and leaves donations untouched
// [INFO] order id=1 owner=g1v3hkuct5d9hkuttpd35kxe2lta047h6lgc6v4g pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] partial fill before cancellation id=1 input=400 grossBAR=398 fee=1 ownerNetBAR=397 remaining=600 donatedFOO=777 donatedBAR=888
// [INFO] order id=1 owner=g1v3hkuct5d9hkuttpd35kxe2lta047h6lgc6v4g pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1377 BAR=888 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Cancelling the partial order refunds only its remaining FOO
// [INFO] partial cancellation id=1 refund=600 donatedFOO=777 donatedBAR=888 globalIndex=0 ownerIndex=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=777 BAR=888 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 4. A full reverse fill leaves the unrelated donations in custody
// [INFO] order id=2 owner=g1v3hkuct5d9hkuttpd35kxe2lta047h6lgc6v4g pair=BAR>FOO status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] full reverse fill id=2 input=1000 grossFOO=996 fee=4 ownerNetFOO=992 donatedFOO=777 donatedBAR=888
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=777 BAR=888 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] donations remain after both settlements FOO=777 BAR=888 firstExecutionFee=1 fullExecutionFee=4 pendingFeeFOO=0 pendingFeeBAR=0 globalIndex=0 ownerIndex=0
