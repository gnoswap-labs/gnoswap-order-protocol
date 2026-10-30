// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/router"
	_ "gno.land/r/gnoswap/router/v1"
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
	routerAddr      = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

var (
	oldOrderID           uint64
	newOrderID           uint64
	aliceFooBefore       int64
	aliceBarBefore       int64
	bobFooBefore         int64
	bobBarBefore         int64
	protocolFeeBarBefore int64
	keeperBarBefore      int64
	inputEscrowBefore    int64
	outputEscrowBefore   int64
	routeArr             string
)

func main(cur realm) {
	setupFeeSnapshot(cur)
	scenarioCreateAliceOrder(cur)
	scenarioChangeFeePolicy(cur)
	scenarioSettleAtSnapshottedRates(cur)
	println("[SCENARIO] done")
}

func setupFeeSnapshot(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "Alice")
	h.RegisterName(bobAddr, "Bob")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(protocolFeeAddr, "ProtocolFee")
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
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), 30)
	lo.SetOrderDeadlines(cross(cur), 600, 86400)
	lo.SetMaxCleanupBatchSize(cross(cur), 7)
	assertConfig(30, 600, 86400, 7)
	h.PrintConfig()
}

func scenarioCreateAliceOrder(cur realm) {
	println("[SCENARIO] 1. Alice creates an order using the current 30-bps fee policy")
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore = bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore = bar.BalanceOf(keeperAddr)
	inputEscrowBefore = foo.BalanceOf(lo.Address())
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	oldOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), oldOrderID)
	h.Eq(maxApprove-1000, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeRate())
	println()
}

func scenarioChangeFeePolicy(cur realm) {
	println("[SCENARIO] 2. The fee policy changes to 10 bps for Bob's later order")
	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeRate(cross(cur), 10)
	assertConfig(10, 600, 86400, 7)
	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 2000)
	bobFooBefore = foo.BalanceOf(bobAddr)
	bobBarBefore = bar.BalanceOf(bobAddr)
	newOrderID = h.Create(0, cur, fooPath, barPath, 2000, 1800, 0, time.Now().Unix()+3600)
	h.Eq(uint64(2), newOrderID)
	h.Eq(int64(10), lo.GetOrder(newOrderID).ExecutionFeeRate())
	h.Eq(bobFooBefore-2000, foo.BalanceOf(bobAddr))
	h.Eq(int64(0), foo.Allowance(bobAddr, lo.Address()))
	h.Eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeRate())
	h.PrintOrder(oldOrderID)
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
	println()
}

func scenarioSettleAtSnapshottedRates(cur realm) {
	println("[SCENARIO] 3. Each keeper fill uses its order's snapshotted fee rate")
	testing.SetRealm(keeperRealm)

	routeArr = fooPath + ":" + barPath + ":500"

	oldOrderSnapshot := *lo.GetOrder(oldOrderID)
	oldInput, oldOutput := h.Execute(0, cur, oldOrderID, 1000, routeArr, "100")
	oldFee := h.FeeFor(oldOutput, oldOrderSnapshot.ExecutionFeeRate())
	h.Ok(oldFee > 0, "30-bps execution fee must be nonzero for Alice's fill")
	h.Eq(int64(1000), oldInput)
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(protocolFeeBarBefore+oldFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(aliceBarBefore+oldOutput-oldFee, bar.BalanceOf(aliceAddr))
	h.Eq(true, lo.GetOrder(oldOrderID) == nil)
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(maxApprove-1000, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(int64(0), foo.Allowance(bobAddr, lo.Address()))
	h.Eq(inputEscrowBefore+2000, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	newOrderSnapshot := *lo.GetOrder(newOrderID)
	newInput, newOutput := h.Execute(0, cur, newOrderID, 2000, routeArr, "100")
	newFee := h.FeeFor(newOutput, newOrderSnapshot.ExecutionFeeRate())
	h.Ok(newFee > 0, "10-bps execution fee must be nonzero for Bob's fill")
	h.Ok(newFee != h.FeeFor(newOutput, oldOrderSnapshot.ExecutionFeeRate()), "10-bps fee must differ from 30 bps on the same gross output")
	h.Eq(int64(2000), newInput)
	h.Eq(bobFooBefore-2000, foo.BalanceOf(bobAddr))
	h.Eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))

	h.Eq(protocolFeeBarBefore+oldFee+newFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(maxApprove-1000, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(int64(0), foo.Allowance(bobAddr, lo.Address()))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(true, lo.GetOrder(newOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(oldOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, oldOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(newOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(bobAddr, newOrderID)))
	h.Info("Both orders settle at their creation-time fee rates")
	h.Detail("Limit execution fees forwarded to ProtocolFee", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore)
	h.Detail("Order indexes", lo.GetOrders().Size())
	println()
}

func assertConfig(executionFeeRate int64, minDuration int64, maxDuration int64, maxCleanupBatchSize int64) {
	config := lo.GetConfig()
	h.Eq(executionFeeRate, config.ExecutionFeeRate())
	h.Eq(minDuration, config.MinOrderDuration())
	h.Eq(maxDuration, config.MaxOrderDuration())
	h.Eq(maxCleanupBatchSize, config.MaxCleanupBatchSize())
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 30 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 600-86400s
//     cleanup : at most 7 orders examined per page
// [SCENARIO] 1. Alice creates an order using the current 30-bps fee policy
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 30 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. The fee policy changes to 10 bps for Bob's later order
// [INFO] CreateOrder by Bob
//     input   : FOO -> BAR, deposit 2000 FOO, minimum output 1800 BAR
//     debited : 2000 FOO from Bob
//     order   : #2 by Bob, FOO -> BAR, OPEN
//     terms   : 2000 FOO for 1800 BAR, slippage 0 bps, execution fee 10 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 2000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 3000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 30 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
// [INFO] Limit configuration
//     fees    : execution fee 10 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 600-86400s
//     cleanup : at most 7 orders examined per page
// [EXPECT] reverted with "unauthorized: caller"
// [EXPECT] reverted with "unauthorized: caller"
// [EXPECT] reverted with "unauthorized: caller"
// [EXPECT] reverted with "unauthorized: caller"
//
// [SCENARIO] 3. Each keeper fill uses its order's snapshotted fee rate
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 1000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 1000 FOO, gross 998 BAR, execution fee 2 BAR
//     owner   : paid 996 BAR to Alice, input refund 0 FOO
//     total   : filled 1000 FOO, gross 998 BAR, execution fee 2 BAR, remaining 0 FOO
//     order   : #1 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #2 by keeper
//     input   : requested 2000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 2000 FOO, gross 1998 BAR, execution fee 1 BAR
//     owner   : paid 1997 BAR to Bob, input refund 0 FOO
//     total   : filled 2000 FOO, gross 1998 BAR, execution fee 1 BAR, remaining 0 FOO
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Both orders settle at their creation-time fee rates
//     Limit execution fees forwarded to ProtocolFee: 3
//     Order indexes: 0
//
// [SCENARIO] done
