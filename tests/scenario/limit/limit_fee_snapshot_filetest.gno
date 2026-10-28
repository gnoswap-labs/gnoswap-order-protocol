// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var t = &testing.T{}

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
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
	setupPoolAndLiquidity(cur)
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
	eq(uint64(1), oldOrderID)
	eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeBps())

	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeBps(cross(cur), 10)
	assertConfig(10, 600, 86400, 7)
	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore := foo.BalanceOf(bobAddr)
	bobBarBefore := bar.BalanceOf(bobAddr)
	newOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	eq(uint64(2), newOrderID)
	eq(int64(10), lo.GetOrder(newOrderID).ExecutionFeeBps())
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	println("[INFO] fee policy update: old order", oldOrderID, "fee bps", lo.GetOrder(oldOrderID).ExecutionFeeBps(), "new order", newOrderID, "fee bps", lo.GetOrder(newOrderID).ExecutionFeeBps())

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	returnedConfig.SetExecutionFeeBps(returnedConfig.ExecutionFeeBps() + 1)
	eq(configSnapshot, *lo.GetConfig())
	testing.SetRealm(aliceRealm)
	aborts(cur, "", func() { lo.SetExecutionFeeBps(cross(cur), 20) })
	aborts(cur, "", func() { lo.SetOrderDeadlines(cross(cur), 600, 7200) })
	aborts(cur, "", func() { lo.SetMaxCleanupBatch(cross(cur), 8) })
	aborts(cur, "", func() { lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0") })
	assertConfig(10, 600, 86400, 7)
	eq(int64(30), lo.GetOrder(oldOrderID).ExecutionFeeBps())
	eq(int64(10), lo.GetOrder(newOrderID).ExecutionFeeBps())

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	oldInput, oldOutput := lo.ExecuteOrder(cross(cur), oldOrderID, 1000, routeArr, "100")
	oldFee := feeFor(oldOutput, 30)

	eq(int64(1000), oldInput)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+oldOutput-oldFee, bar.BalanceOf(aliceAddr))
	eq(true, lo.GetOrder(oldOrderID) == nil)
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	newInput, newOutput := lo.ExecuteOrder(cross(cur), newOrderID, 1000, routeArr, "100")
	newFee := feeFor(newOutput, 10)

	eq(int64(1000), newInput)
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+oldFee+newFee {
		panic("protocol_fee must receive both orders' execution fees")
	}

	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(true, lo.GetOrder(newOrderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(oldOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, oldOrderID)))
	eq(false, lo.GetOrders().Has(plimit.OrderKey(newOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(bobAddr, newOrderID)))
	println("[RESULT] old/new gross outputs", oldOutput, newOutput, "snapshotted fees", oldFee, newFee, "protocol-fee delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)
	tokenFaucet(cur, fooPath, bobAddr)
	tokenFaucet(cur, barPath, bobAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(cross(cur), barPath, fooPath, fee500, -10000, 10000, "10000000", "10000000", "0", "0", time.Now().Unix()+3600, aliceAddr, "")
}

func tokenFaucet(cur realm, tokenPath string, to address) {
	testing.SetRealm(adminRealm)

	const amount int64 = 5_000_000_000
	if tokenPath == fooPath {
		foo.Transfer(cross(cur), to, amount)
	} else if tokenPath == barPath {
		bar.Transfer(cross(cur), to, amount)
	}
}

func feeFor(cumulativeOutput int64, executionFeeBps int64) int64 {
	return cumulativeOutput * executionFeeBps / 10000
}

func assertConfig(executionFeeBps int64, minDuration int64, maxDuration int64, maxBatch int64) {
	config := lo.GetConfig()
	eq(executionFeeBps, config.ExecutionFeeBps())
	eq(minDuration, config.MinOrderDuration())
	eq(maxDuration, config.MaxOrderDuration())
	eq(maxBatch, config.MaxCleanupBatch())
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

// Output:
// [SCENARIO] Execution-fee policy updates affect new orders but preserve each order's fee snapshot
// [INFO] fee policy update: old order 1 fee bps 30 new order 2 fee bps 10
// [RESULT] old/new gross outputs 997 997 snapshotted fees 2 0 protocol-fee delta 4 live indexes 0 0
