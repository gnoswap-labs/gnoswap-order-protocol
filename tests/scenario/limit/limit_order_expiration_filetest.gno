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
	aliceAddr       = testutils.TestAddress("expiry-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("expiry-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)

	lo.SetMaxCleanupBatch(cross(cur), 2)
	eq(int64(2), lo.GetConfig().MaxCleanupBatch())

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	escrowBefore := foo.BalanceOf(lo.Address())

	// A live and a terminal record precede the expired records in ID order.
	firstID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)
	terminalID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)
	firstExpiredAt := time.Now().Unix() + 600
	partialID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, firstExpiredAt,
	)
	lastExpiredID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		2000, 1800, 0, firstExpiredAt,
	)
	eq(uint64(1), firstID)
	eq(uint64(2), terminalID)
	eq(uint64(3), partialID)
	eq(uint64(4), lastExpiredID)
	eq(int64(1000), lo.CancelOrder(cross(cur), terminalID))
	eq(aliceFooBefore-4000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+4000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(keeperRealm)
	routeArr := fooPath + ":" + barPath + ":500"
	actualInput, routerNetOutput := lo.ExecuteOrder(cross(cur), partialID, 400, routeArr, "100")
	eq(int64(400), actualInput)
	fee := feeFor(routerNetOutput, 50)
	eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+fee {
		panic("protocol_fee must receive the Limit execution fee")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(escrowBefore+3600, foo.BalanceOf(lo.Address()))

	testing.SkipHeights(121)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), partialID, 100, routeArr, "100")
	})
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))

	// maxOrders=10 is capped by the configured scan bound of 2. Both examined
	// records are skipped (one live, one terminal), so no later order expires.
	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	eq(0, expired)
	eq(uint64(2), cursor)
	eq(plimit.OrderStatusActive, lo.GetOrder(firstID).Status())
	eq(plimit.OrderStatusCancelled, lo.GetOrder(terminalID).Status())
	eq(plimit.OrderStatusActive, lo.GetOrder(partialID).Status())
	eq(int64(400), lo.GetOrder(partialID).FilledInput())
	eq(aliceFooBefore-4000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+3600, foo.BalanceOf(lo.Address()))

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 1)
	eq(1, expired)
	eq(uint64(3), cursor)
	eq(plimit.OrderStatusExpired, lo.GetOrder(partialID).Status())
	eq(int64(400), lo.GetOrder(partialID).FilledInput())
	eq(int64(600), lo.GetOrder(partialID).RefundedInput())
	eq(int64(0), lo.GetOrder(partialID).RemainingInput())
	eq(routerNetOutput, lo.GetOrder(partialID).GrossOutput())
	eq(fee, lo.GetOrder(partialID).ExecutionFee())
	eq(aliceFooBefore-3400, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+3000, foo.BalanceOf(lo.Address()))
	eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+fee {
		panic("protocol_fee must retain the expired order's execution fee")
	}
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 1)
	eq(1, expired)
	eq(uint64(0), cursor)
	eq(plimit.OrderStatusExpired, lo.GetOrder(lastExpiredID).Status())
	eq(int64(2000), lo.GetOrder(lastExpiredID).RefundedInput())
	eq(int64(0), lo.GetOrder(lastExpiredID).RemainingInput())
	eq(aliceFooBefore-1400, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+1000, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	expired, cursor = lo.CleanupExpiredOrders(cross(cur), lastExpiredID, 10)
	eq(0, expired)
	eq(uint64(0), cursor)
	expired, cursor = lo.CleanupExpiredOrders(cross(cur), 0, 0)
	eq(0, expired)
	eq(uint64(0), cursor)
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()
	eq(4, orders.Size())
	eq(4, ownerOrders.Size())
	eq(uint64(4), orders.Get(plimit.OrderKey(lastExpiredID)).(*plimit.Order).ID())
	eq(lastExpiredID, ownerOrders.Get(plimit.OwnerOrderKey(aliceAddr, lastExpiredID)).(uint64))
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)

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
		"1000000",
		"1000000",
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
