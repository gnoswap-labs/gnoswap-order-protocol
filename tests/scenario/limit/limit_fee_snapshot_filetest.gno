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
	lo.SetExecutionFeeBps(cross(cur), 30)
	lo.SetOrderDeadlines(cross(cur), 600, 86400)
	lo.SetMaxCleanupBatch(cross(cur), 7)
	assertConfig(30, 600, 86400, 7)
	println("[SCENARIO] Execution-fee policy updates affect new orders but preserve each order's fee snapshot")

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
	h.Eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeBps())

	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeBps(cross(cur), 10)
	assertConfig(10, 600, 86400, 7)
	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore := foo.BalanceOf(bobAddr)
	bobBarBefore := bar.BalanceOf(bobAddr)
	newOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(2), newOrderID)
	h.Eq(int64(10), lo.GetOrder(newOrderID).ExecutionFeeBps())
	h.Eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	println("[INFO] fee policy update: old order", oldOrderID, "fee bps", lo.GetOrder(oldOrderID).ExecutionFeeBps(), "new order", newOrderID, "fee bps", lo.GetOrder(newOrderID).ExecutionFeeBps())

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	returnedConfig.SetExecutionFeeBps(returnedConfig.ExecutionFeeBps() + 1)
	h.Eq(configSnapshot, *lo.GetConfig())
	testing.SetRealm(aliceRealm)
	h.Aborts(0, cur, "", func() { lo.SetExecutionFeeBps(cross(cur), 20) })
	h.Aborts(0, cur, "", func() { lo.SetOrderDeadlines(cross(cur), 600, 7200) })
	h.Aborts(0, cur, "", func() { lo.SetMaxCleanupBatch(cross(cur), 8) })
	h.Aborts(0, cur, "", func() { lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0") })
	assertConfig(10, 600, 86400, 7)
	h.Eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeBps())
	h.Eq(int64(10), lo.GetOrder(newOrderID).ExecutionFeeBps())

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	oldInput, oldOutput := lo.ExecuteOrder(cross(cur), oldOrderID, 1000, routeArr, "100")
	oldFee := h.FeeFor(oldOutput, 30)

	h.Eq(int64(1000), oldInput)
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+oldOutput-oldFee, bar.BalanceOf(aliceAddr))
	h.Eq(true, lo.GetOrder(oldOrderID) == nil)
	h.Eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	newInput, newOutput := lo.ExecuteOrder(cross(cur), newOrderID, 1000, routeArr, "100")
	newFee := h.FeeFor(newOutput, 10)

	h.Eq(int64(1000), newInput)
	h.Eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	h.Eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+oldFee+newFee {
		panic("protocol_fee must receive both orders' execution fees")
	}

	h.Eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(true, lo.GetOrder(newOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(oldOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, oldOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(newOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(bobAddr, newOrderID)))
	println("[RESULT] old/new gross outputs", oldOutput, newOutput, "snapshotted fees", oldFee, newFee, "protocol-fee delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func assertConfig(executionFeeBps int64, minDuration int64, maxDuration int64, maxBatch int64) {
	config := lo.GetConfig()
	h.Eq(executionFeeBps, config.ExecutionFeeBps())
	h.Eq(minDuration, config.MinOrderDuration())
	h.Eq(maxDuration, config.MaxOrderDuration())
	h.Eq(maxBatch, config.MaxCleanupBatch())
}

// Output:
// [SCENARIO] Execution-fee policy updates affect new orders but preserve each order's fee snapshot
// [INFO] fee policy update: old order 1 fee bps 30 new order 2 fee bps 10
// [RESULT] old/new gross outputs 997 997 snapshotted fees 2 0 protocol-fee delta 4 live indexes 0 0
