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

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr       = testutils.TestAddress("cursor-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("cursor-keeper")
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
	println("[SCENARIO] Bounded cleanup resumes from a deleted cursor and leaves no-expiry orders live")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	noExpiryID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, 0)
	expiry := time.Now().Unix() + 600
	firstExpiredID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)
	lastExpiredID := lo.CreateOrder(cross(cur), fooPath, barPath, 2000, 1800, 0, expiry)

	eq(uint64(1), noExpiryID)
	eq(uint64(2), firstExpiredID)
	eq(uint64(3), lastExpiredID)
	eq(int64(0), lo.GetOrder(noExpiryID).ExpiresAt())
	eq(3, lo.GetOrders().Size())
	eq(3, lo.GetOrdersByOwner().Size())
	println("[INFO] created IDs:", noExpiryID, firstExpiredID, lastExpiredID, "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	testing.SkipHeights(121)

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	eq(1, expired)
	eq(uint64(firstExpiredID), cursor)
	eq(plimit.OrderStatusOpen, lo.GetOrder(noExpiryID).Status(time.Now().Unix()))
	eq(true, lo.GetOrder(firstExpiredID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(firstExpiredID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, firstExpiredID)))
	eq(true, lo.GetOrders().Has(plimit.OrderKey(lastExpiredID)))
	eq(aliceFooBefore-3000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+3000, foo.BalanceOf(lo.Address()))
	println("[INFO] cleanup page 1: refunded", expired, "cursor", cursor, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBefore)

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 1)
	eq(1, expired)
	eq(uint64(0), cursor)
	eq(true, lo.GetOrder(lastExpiredID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(lastExpiredID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, lastExpiredID)))
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	println("[INFO] cleanup page 2: refunded", expired, "cursor", cursor, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBefore)

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), lastExpiredID, 10)
	eq(0, expired)
	eq(uint64(0), cursor)
	expired, cursor = lo.CleanupExpiredOrders(cross(cur), 0, 0)
	eq(0, expired)
	eq(uint64(0), cursor)

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	eq(1, orders.Size())
	eq(1, ownerOrders.Size())
	eq(true, orders.Has(plimit.OrderKey(noExpiryID)))
	eq(true, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, noExpiryID)))
	eq(true, lo.GetOrder(firstExpiredID) == nil)
	eq(true, lo.GetOrder(lastExpiredID) == nil)
	eq(plimit.OrderStatusOpen, lo.GetOrder(noExpiryID).Status(time.Now().Unix()))
	eq(true, lo.GetOrder(noExpiryID).IsActive(time.Now().Unix()))
	println("[EXPECTED] after cleanup: non-expiring order", noExpiryID, "remains", lo.GetOrder(noExpiryID).Status(time.Now().Unix()), "live indexes", orders.Size(), ownerOrders.Size())

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	actualInput, grossOutput := lo.ExecuteOrder(cross(cur), noExpiryID, 400, routeArr, "100")
	fee := feeFor(grossOutput, 50)

	eq(int64(400), actualInput)
	eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(noExpiryID).Status(time.Now().Unix()))
	eq(int64(400), lo.GetOrder(noExpiryID).FilledInput())
	eq(int64(600), lo.GetOrder(noExpiryID).RemainingInput())
	eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+fee {
		panic("protocol_fee must receive the no-expiry order's execution fee")
	}

	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	testing.SetRealm(aliceRealm)

	refundIn := lo.CancelOrder(cross(cur), noExpiryID)
	eq(int64(600), refundIn)
	eq(true, lo.GetOrder(noExpiryID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(noExpiryID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, noExpiryID)))
	eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	println("[RESULT] no-expiry order remained executable and cancellable; refund", refundIn, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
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
	position.Mint(cross(cur), barPath, fooPath, fee500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, aliceAddr, "")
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

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Bounded cleanup resumes from a deleted cursor and leaves no-expiry orders live
// [INFO] created IDs: 1 2 3 live indexes: 3 3
// [INFO] cleanup page 1: refunded 1 cursor 2 live indexes 2 2 input escrow delta 3000
// [INFO] cleanup page 2: refunded 1 cursor 0 live indexes 1 1 input escrow delta 1000
// [EXPECTED] after cleanup: non-expiring order 1 remains OPEN live indexes 1 1
// [RESULT] no-expiry order remained executable and cancellable; refund 600 live indexes 0 0 input escrow delta 0
