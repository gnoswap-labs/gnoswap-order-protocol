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
	aliceAddr       = testutils.TestAddress("execution-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	bobAddr         = testutils.TestAddress("execution-bob")
	bobRealm        = testing.NewUserRealm(bobAddr)
	keeperAddr      = testutils.TestAddress("execution-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	routeArr := fooPath + ":" + barPath + ":500"

	// Admin policy changes affect new orders; each order retains its own fee.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeBps(cross(cur), 30)
	lo.SetOrderDeadlines(cross(cur), 600, 86400)
	lo.SetMaxCleanupBatch(cross(cur), 7)
	assertConfig(30, 600, 86400, 7)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	oldOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)
	eq(uint64(1), oldOrderID)
	eq(int64(30), lo.GetOrder(oldOrderID).FeeBps())

	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeBps(cross(cur), 10)
	assertConfig(10, 600, 86400, 7)
	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore := foo.BalanceOf(bobAddr)
	bobBarBefore := bar.BalanceOf(bobAddr)
	newOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)
	eq(uint64(2), newOrderID)
	eq(int64(10), lo.GetOrder(newOrderID).FeeBps())
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))

	// Invalid fills leave escrow and both orders unchanged.
	testing.SetRealm(keeperRealm)
	escrowBeforeInvalid := foo.BalanceOf(lo.Address())
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 0, routeArr, "100")
	})
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 1001, routeArr, "100")
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	eq(aliceBarBefore, bar.BalanceOf(aliceAddr))
	eq(bobBarBefore, bar.BalanceOf(bobAddr))
	eq(protocolFeeBarBefore, bar.BalanceOf(protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(escrowBeforeInvalid, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), lo.GetOrder(oldOrderID).FilledInput())
	eq(int64(0), lo.GetOrder(newOrderID).FilledInput())

	testing.SetRealm(aliceRealm)
	// Dependency-owned admin errors are checked for denial and unchanged policy/state without pinning their wording.
	aborts(cur, "", func() {
		lo.SetExecutionFeeBps(cross(cur), 20)
	})
	aborts(cur, "", func() {
		lo.SetOrderDeadlines(cross(cur), 600, 7200)
	})
	aborts(cur, "", func() {
		lo.SetMaxCleanupBatch(cross(cur), 8)
	})
	aborts(cur, "", func() {
		lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	})
	assertConfig(10, 600, 86400, 7)
	eq(int64(30), lo.GetOrder(oldOrderID).FeeBps())
	eq(int64(10), lo.GetOrder(newOrderID).FeeBps())
	testing.SetRealm(keeperRealm)

	// A partial execution establishes live state before a same-version upgrade.
	oldInput1, oldOutput1 := lo.ExecuteOrder(cross(cur), oldOrderID, 400, routeArr, "100")
	eq(int64(400), oldInput1)
	oldFee1 := feeFor(oldOutput1, 30)
	eq(aliceBarBefore+oldOutput1-oldFee1, bar.BalanceOf(aliceAddr))
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+oldFee1 {
		panic("protocol_fee must receive the old order's execution fee")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	oldPartial := lo.GetOrder(oldOrderID)
	eq(plimit.OrderStatusActive, oldPartial.Status())
	eq(int64(400), oldPartial.FilledInput())
	eq(int64(600), oldPartial.RemainingInput())
	eq(oldOutput1, oldPartial.GrossOutput())
	eq(oldFee1, oldPartial.ExecutionFee())
	eq(oldOutput1-oldFee1, oldPartial.GrossOutput()-oldPartial.ExecutionFee())

	testing.SetRealm(adminRealm)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	assertConfig(10, 600, 86400, 7)
	oldAfterUpgrade := lo.GetOrder(oldOrderID)
	eq(plimit.OrderStatusActive, oldAfterUpgrade.Status())
	eq(int64(400), oldAfterUpgrade.FilledInput())
	eq(int64(600), oldAfterUpgrade.RemainingInput())
	eq(int64(30), oldAfterUpgrade.FeeBps())
	eq(oldOutput1, oldAfterUpgrade.GrossOutput())
	eq(oldFee1, oldAfterUpgrade.ExecutionFee())
	orders := lo.GetOrders()
	eq(oldOrderID, orders.Get(plimit.OrderKey(oldOrderID)).(*plimit.Order).ID())
	eq(newOrderID, orders.Get(plimit.OrderKey(newOrderID)).(*plimit.Order).ID())

	// Finish the old order at its snapshotted fee, then execute the new-fee order.
	testing.SetRealm(keeperRealm)
	oldInput2, oldOutput2 := lo.ExecuteOrder(cross(cur), oldOrderID, 600, routeArr, "100")
	eq(int64(600), oldInput2)
	oldGross := oldOutput1 + oldOutput2
	oldTotalFee := feeFor(oldGross, 30)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+oldGross-oldTotalFee, bar.BalanceOf(aliceAddr))
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+oldTotalFee {
		panic("protocol_fee must receive the old order's cumulative execution fee")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(plimit.OrderStatusExecuted, lo.GetOrder(oldOrderID).Status())
	eq(int64(30), lo.GetOrder(oldOrderID).FeeBps())
	eq(oldGross, lo.GetOrder(oldOrderID).GrossOutput())
	eq(oldTotalFee, lo.GetOrder(oldOrderID).ExecutionFee())
	eq(oldGross-oldTotalFee, lo.GetOrder(oldOrderID).GrossOutput()-lo.GetOrder(oldOrderID).ExecutionFee())

	newInput, newOutput := lo.ExecuteOrder(cross(cur), newOrderID, 1000, routeArr, "100")
	eq(int64(1000), newInput)
	newFee := feeFor(newOutput, 10)
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+oldTotalFee+newFee {
		panic("protocol_fee must receive both orders' execution fees")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(plimit.OrderStatusExecuted, lo.GetOrder(newOrderID).Status())
	eq(int64(10), lo.GetOrder(newOrderID).FeeBps())
	eq(newOutput, lo.GetOrder(newOrderID).GrossOutput())
	eq(newFee, lo.GetOrder(newOrderID).ExecutionFee())
	ownerOrders := lo.GetOrdersByOwner()
	eq(oldOrderID, ownerOrders.Get(plimit.OwnerOrderKey(aliceAddr, oldOrderID)).(uint64))
	eq(newOrderID, ownerOrders.Get(plimit.OwnerOrderKey(bobAddr, newOrderID)).(uint64))

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-011]", func() {
		lo.ExecuteOrder(cross(cur), oldOrderID, 1, routeArr, "100")
	})
	eq(aliceBarBefore+oldGross-oldTotalFee, bar.BalanceOf(aliceAddr))
	eq(bobBarBefore+newOutput-newFee, bar.BalanceOf(bobAddr))
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+oldTotalFee+newFee {
		panic("protocol_fee must retain the execution fees after a rejected fill")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)
	tokenFaucet(cur, fooPath, bobAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee500,
		-10000,
		10000,
		"10000000",
		"10000000",
		"0",
		"0",
		time.Now().Unix()+3600,
		aliceAddr,
		"",
	)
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

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}

func assertConfig(feeBps int64, minDuration int64, maxDuration int64, maxBatch int64) {
	config := lo.GetConfig()
	eq(feeBps, config.ExecutionFeeBps())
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
