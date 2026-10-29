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
	aliceAddr       = testutils.TestAddress("fee-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	bobAddr         = testutils.TestAddress("fee-bob")
	bobRealm        = testing.NewUserRealm(bobAddr)
	keeperAddr      = testutils.TestAddress("fee-keeper")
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
	h.Fund(0, cur, fooPath, bobAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, bobAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "10000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 30)
	lo.SetOrderDeadlines(cross(cur), 600, 86400)
	lo.SetMaxCleanupBatchSize(cross(cur), 7)
	assertConfig(30, 600, 86400, 7)
	h.PrintConfig()
	println("[SCENARIO] 1. Alice creates an order using the current 30-bps fee policy")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	oldOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), oldOrderID)
	h.Eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeRate())
	h.PrintOrder(oldOrderID)
	h.PrintEscrow()

	println("[SCENARIO] 2. The fee policy changes to 10 bps for Bob's later order")
	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeRate(cross(cur), 10)
	assertConfig(10, 600, 86400, 7)
	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore := foo.BalanceOf(bobAddr)
	bobBarBefore := bar.BalanceOf(bobAddr)
	newOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(2), newOrderID)
	h.Eq(int64(10), lo.GetOrder(newOrderID).ExecutionFeeRate())
	h.Eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	h.Info("fee policy snapshots", "oldOrderID", oldOrderID, "oldFeeRateBps", lo.GetOrder(oldOrderID).ExecutionFeeRate(),
		"newOrderID", newOrderID, "newFeeRateBps", lo.GetOrder(newOrderID).ExecutionFeeRate(),
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(oldOrderID)
	h.PrintOrder(newOrderID)
	h.PrintEscrow()
	h.PrintConfig()

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	h.Ok(returnedConfig.SetExecutionFeeRate(returnedConfig.ExecutionFeeRate()+1) == nil, "returned config copy accepts a valid execution fee rate")
	h.Eq(configSnapshot, *lo.GetConfig())
	testing.SetRealm(aliceRealm)
	h.Aborts(0, cur, "unauthorized: caller", func() { lo.SetExecutionFeeRate(cross(cur), 20) })
	h.Aborts(0, cur, "unauthorized: caller", func() { lo.SetOrderDeadlines(cross(cur), 600, 7200) })
	h.Aborts(0, cur, "unauthorized: caller", func() { lo.SetMaxCleanupBatchSize(cross(cur), 8) })
	h.Aborts(0, cur, "unauthorized: caller", func() { lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0") })
	assertConfig(10, 600, 86400, 7)
	h.Eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeRate())
	h.Eq(int64(10), lo.GetOrder(newOrderID).ExecutionFeeRate())

	println("[SCENARIO] 3. Each keeper fill uses its order's snapshotted fee rate")
	testing.SetRealm(keeperRealm)

	h.PrintOrder(oldOrderID)
	h.PrintOrder(newOrderID)
	h.PrintEscrow()

	routeArr := fooPath + ":" + barPath + ":500"
	oldOrderSnapshot := *lo.GetOrder(oldOrderID)
	oldInput, oldOutput := lo.ExecuteOrder(cross(cur), oldOrderID, 1000, routeArr, "100")
	oldFee := h.FeeFor(oldOutput, oldOrderSnapshot.ExecutionFeeRate())

	h.Eq(int64(1000), oldInput)
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+oldOutput-oldFee, bar.BalanceOf(aliceAddr))
	h.Eq(true, lo.GetOrder(oldOrderID) == nil)
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	newOrderSnapshot := *lo.GetOrder(newOrderID)
	newInput, newOutput := lo.ExecuteOrder(cross(cur), newOrderID, 1000, routeArr, "100")
	newFee := h.FeeFor(newOutput, newOrderSnapshot.ExecutionFeeRate())

	h.Eq(int64(1000), newInput)
	h.Eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	h.Eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+oldFee+newFee {
		panic("protocol_fee must receive both orders' execution fees")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(true, lo.GetOrder(newOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(oldOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, oldOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(newOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(bobAddr, newOrderID)))
	h.Info("orders settled at snapshotted rates", "oldOrderID", oldOrderID, "oldGrossOutput", oldOutput,
		"oldFee", oldFee, "oldOwnerNet", bar.BalanceOf(aliceAddr)-aliceBarBefore,
		"newOrderID", newOrderID, "newGrossOutput", newOutput, "newFee", newFee,
		"newOwnerNet", bar.BalanceOf(bobAddr)-bobBarBefore,
		"protocolFeeDelta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(oldOrderID)
	h.PrintOrder(newOrderID)
	h.PrintEscrow()
}

func assertConfig(executionFeeRate int64, minDuration int64, maxDuration int64, maxCleanupBatchSize int64) {
	config := lo.GetConfig()
	h.Eq(executionFeeRate, config.ExecutionFeeRate())
	h.Eq(minDuration, config.MinOrderDuration())
	h.Eq(maxDuration, config.MaxOrderDuration())
	h.Eq(maxCleanupBatchSize, config.MaxCleanupBatchSize())
}

// Output:
// [INFO] config executionFeeRate=30 minMakingAmount=100 dustThreshold=100 minOrderDuration=600 maxOrderDuration=86400 maxCleanupBatchSize=7
// [SCENARIO] 1. Alice creates an order using the current 30-bps fee policy
// [INFO] order id=1 owner=g1vejk2ttpd35kxe2lta047h6lta047h6lgvnpkh pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=30 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. The fee policy changes to 10 bps for Bob's later order
// [INFO] fee policy snapshots oldOrderID=1 oldFeeRateBps=30 newOrderID=2 newFeeRateBps=10 globalIndex=2 ownerIndex=2
// [INFO] order id=1 owner=g1vejk2ttpd35kxe2lta047h6lta047h6lgvnpkh pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=30 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] order id=2 owner=g1vejk2ttzda397h6lta047h6lta047h6ly2349y pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=10 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=2000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] config executionFeeRate=10 minMakingAmount=100 dustThreshold=100 minOrderDuration=600 maxOrderDuration=86400 maxCleanupBatchSize=7
// [EXPECT] abort contains="unauthorized: caller"
// [EXPECT] abort contains="unauthorized: caller"
// [EXPECT] abort contains="unauthorized: caller"
// [EXPECT] abort contains="unauthorized: caller"
// [SCENARIO] 3. Each keeper fill uses its order's snapshotted fee rate
// [INFO] order id=1 owner=g1vejk2ttpd35kxe2lta047h6lta047h6lgvnpkh pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=30 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] order id=2 owner=g1vejk2ttzda397h6lta047h6lta047h6ly2349y pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=10 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=2 ownerIndex=2
// [INFO] escrow FOO=2000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] orders settled at snapshotted rates oldOrderID=1 oldGrossOutput=997 oldFee=2 oldOwnerNet=995 newOrderID=2 newGrossOutput=997 newFee=0 newOwnerNet=997 protocolFeeDelta=4 globalIndex=0 ownerIndex=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] order id=2 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
