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
	sharedFee500           uint32 = 500
	sharedExecutionFeeRate int64  = 50
	sharedMaxApprove       int64  = 9223372036854775806
	sharedFooPath                 = "gno.land/r/onbloc/foo.FOO"
	sharedBarPath                 = "gno.land/r/onbloc/bar.BAR"
)

var (
	sharedAdminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	sharedAdminRealm    = testing.NewUserRealm(sharedAdminAddr)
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
	testing.SetRealm(sharedAdminRealm)
	h.CreatePool(0, cur, sharedFee500)
	h.Fund(0, cur, sharedFooPath, sharedAliceAddr, 5_000_000_000)
	h.Fund(0, cur, sharedBarPath, sharedAliceAddr, 5_000_000_000)
	h.Fund(0, cur, sharedFooPath, sharedBobAddr, 5_000_000_000)
	h.Fund(0, cur, sharedBarPath, sharedBobAddr, 5_000_000_000)
	testing.SetRealm(sharedAliceRealm)
	h.Mint(0, cur, sharedFee500, "1000000")

	route := sharedFooPath + ":" + sharedBarPath + ":500"

	testing.SetRealm(sharedAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, sharedKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), sharedExecutionFeeRate)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	h.PrintConfig()
	h.Eq(uint64(0), router.GetSwapFee())
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(sharedBarPath))
	println("[SCENARIO] 1. Alice's partial fill leaves BAR execution fees pending while her FOO principal remains escrowed")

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

	h.PrintOrder(aliceOrderID)
	h.PrintEscrow()
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(fooEscrowBefore+1000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(sharedAdminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(sharedKeeperRealm)

	aliceFirstInput, aliceFirstOutput := lo.ExecuteOrder(cross(cur), aliceOrderID, 400, route, "100")
	h.Eq(int64(400), aliceFirstInput)

	aliceFirstFee := h.FeeFor(aliceFirstOutput, sharedExecutionFeeRate)
	h.Ok(aliceFirstFee > 0, "Alice partial fill must accrue a positive BAR execution fee")

	alicePartial := lo.GetOrder(aliceOrderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, alicePartial.Status(time.Now().Unix()))
	h.Eq(int64(400), alicePartial.FilledInput())
	h.Eq(int64(600), alicePartial.RemainingInput())
	h.Eq(aliceFirstOutput, alicePartial.GrossOutput())
	h.Eq(aliceFirstFee, alicePartial.ExecutionFee())
	h.Eq(aliceBarBefore+aliceFirstOutput-aliceFirstFee, bar.BalanceOf(sharedAliceAddr))
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+aliceFirstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceFirstFee, lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(protocolFeeBarBefore, bar.BalanceOf(sharedProtocolAddr))
	h.Eq(protocolFeeAccountingBefore, sharedProtocolFeeAccounting(sharedBarPath))
	sharedAssertNoSpenderAllowances()
	h.Info("Alice partial fill", "id", aliceOrderID, "input", aliceFirstInput,
		"grossBAR", aliceFirstOutput, "fee", aliceFirstFee,
		"pendingFeeBAR", lo.GetPendingExecutionFeeAmount(sharedBarPath),
		"remainingFOO", alicePartial.RemainingInput())
	h.PrintOrder(aliceOrderID)
	h.PrintEscrow()

	alicePartialSnapshot := *alicePartial

	println("[SCENARIO] 2. Bob's BAR principal is refunded without consuming Alice's pending BAR fee")
	testing.SetRealm(sharedBobRealm)
	bar.Approve(cross(cur), lo.Address(), sharedMaxApprove)
	bobOrderID := lo.CreateOrder(
		cross(cur), sharedBarPath, sharedFooPath,
		900, 800, 0, time.Now().Unix()+3600,
	)

	h.Eq(bobBarBefore-900, bar.BalanceOf(sharedBobAddr))
	h.Eq(bobFooBefore, foo.BalanceOf(sharedBobAddr))
	h.Eq(fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+aliceFirstFee+900, bar.BalanceOf(lo.Address()))
	h.Eq(aliceFirstFee, lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(aliceOrderID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(bobOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, aliceOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, bobOrderID)))
	h.PrintOrder(bobOrderID)
	h.PrintEscrow()

	testing.SetRealm(sharedBobRealm)

	bobRefund := lo.CancelOrder(cross(cur), bobOrderID)
	h.Eq(int64(900), bobRefund)
	h.Eq(bobBarBefore, bar.BalanceOf(sharedBobAddr))
	h.Eq(bobFooBefore, foo.BalanceOf(sharedBobAddr))
	h.Eq(fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore+aliceFirstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceFirstFee, lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(aliceBarBefore+aliceFirstOutput-aliceFirstFee, bar.BalanceOf(sharedAliceAddr))
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(aliceOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(bobOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, aliceOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, bobOrderID)))
	aliceAfterBobCancel := lo.GetOrder(aliceOrderID)
	h.Eq(alicePartialSnapshot.FilledInput(), aliceAfterBobCancel.FilledInput())
	h.Eq(alicePartialSnapshot.RemainingInput(), aliceAfterBobCancel.RemainingInput())
	h.Eq(alicePartialSnapshot.GrossOutput(), aliceAfterBobCancel.GrossOutput())
	h.Eq(alicePartialSnapshot.ExecutionFee(), aliceAfterBobCancel.ExecutionFee())
	h.Eq(protocolFeeBarBefore, bar.BalanceOf(sharedProtocolAddr))
	h.Eq(protocolFeeAccountingBefore, sharedProtocolFeeAccounting(sharedBarPath))
	sharedAssertNoSpenderAllowances()
	h.Info("Bob cancellation", "id", bobOrderID, "principalRefund", bobRefund,
		"alicePendingBAR", lo.GetPendingExecutionFeeAmount(sharedBarPath),
		"aliceRemainingFOO", aliceAfterBobCancel.RemainingInput(),
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(aliceOrderID)
	h.PrintOrder(bobOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 3. Alice completes her order and her pending fee is forwarded exactly once")
	testing.SetRealm(sharedAdminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	testing.SetRealm(sharedKeeperRealm)

	aliceSecondInput, aliceSecondOutput := lo.ExecuteOrder(cross(cur), aliceOrderID, 600, route, "100")
	h.Eq(int64(600), aliceSecondInput)

	aliceCumulativeGross := aliceFirstOutput + aliceSecondOutput
	aliceCumulativeFee := h.FeeFor(aliceCumulativeGross, sharedExecutionFeeRate)
	aliceSecondFee := aliceCumulativeFee - aliceFirstFee
	h.Ok(aliceSecondFee > 0, "final fill must add an incremental BAR execution fee")
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(aliceBarBefore+aliceCumulativeGross-aliceCumulativeFee, bar.BalanceOf(sharedAliceAddr))
	h.Eq(bobBarBefore, bar.BalanceOf(sharedBobAddr))
	h.Eq(bobFooBefore, foo.BalanceOf(sharedBobAddr))
	h.Eq(keeperFooBefore, foo.BalanceOf(sharedKeeperAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(sharedKeeperAddr))
	h.Eq(protocolFeeAccountingBefore+aliceCumulativeFee, sharedProtocolFeeAccounting(sharedBarPath))
	h.Eq(protocolFeeBarBefore+aliceCumulativeFee, bar.BalanceOf(sharedProtocolAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(aliceOrderID) == nil)
	h.Eq(true, lo.GetOrder(bobOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(aliceOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(bobOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, aliceOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, bobOrderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	sharedAssertNoSpenderAllowances()
	h.Info("Alice completed after Bob refund", "id", aliceOrderID,
		"cumulativeGrossBAR", aliceCumulativeGross, "cumulativeFee", aliceCumulativeFee,
		"ownerNetBAR", bar.BalanceOf(sharedAliceAddr)-aliceBarBefore,
		"forwardedFeeBAR", sharedProtocolFeeAccounting(sharedBarPath)-protocolFeeAccountingBefore,
		"FOOEscrowDelta", foo.BalanceOf(lo.Address())-fooEscrowBefore,
		"BAREscrowDelta", bar.BalanceOf(lo.Address())-barEscrowBefore,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(aliceOrderID)
	h.PrintOrder(bobOrderID)
	h.PrintEscrow()
}

func sharedProtocolFeeAccounting(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func sharedAssertNoSpenderAllowances() {
	h.Eq(int64(0), foo.Allowance(lo.Address(), sharedRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), sharedRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), sharedProtocolAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), sharedProtocolAddr))
}

// Output:
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. Alice's partial fill leaves BAR execution fees pending while her FOO principal remains escrowed
// [INFO] order id=1 owner=g1v9kxjcm994eksctjv4j97h6lta047h6l006fx4 pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] Alice partial fill id=1 input=400 grossBAR=398 fee=1 pendingFeeBAR=1 remainingFOO=600
// [INFO] order id=1 owner=g1v9kxjcm994eksctjv4j97h6lta047h6l006fx4 pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=1 pendingFeeFOO=0 pendingFeeBAR=1
// [SCENARIO] 2. Bob's BAR principal is refunded without consuming Alice's pending BAR fee
// [INFO] order id=2 owner=g1vfhkyttndpshyetyta047h6lta047h6lx7xjh8 pair=BAR>FOO status=OPEN making=900 taking=800 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=0 refunded=0 remaining=900 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=600 BAR=901 pendingFeeFOO=0 pendingFeeBAR=1
// [INFO] Bob cancellation id=2 principalRefund=900 alicePendingBAR=1 aliceRemainingFOO=600 globalIndex=1 ownerIndex=1
// [INFO] order id=1 owner=g1v9kxjcm994eksctjv4j97h6lta047h6l006fx4 pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234571490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] order id=2 status=removed globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=1 pendingFeeFOO=0 pendingFeeBAR=1
// [SCENARIO] 3. Alice completes her order and her pending fee is forwarded exactly once
// [INFO] Alice completed after Bob refund id=1 cumulativeGrossBAR=996 cumulativeFee=4 ownerNetBAR=992 forwardedFeeBAR=4 FOOEscrowDelta=0 BAREscrowDelta=0 globalIndex=0 ownerIndex=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
