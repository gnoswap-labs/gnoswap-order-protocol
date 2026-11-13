// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/order/whitelist"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	whitelistFooPath           = "gno.land/r/onbloc/foo.FOO"
	whitelistBarPath           = "gno.land/r/onbloc/bar.BAR"
	whitelistFee        uint32 = 500
	alternateFee        uint32 = 100
	whitelistMaxApprove int64  = 9223372036854775806
)

var (
	whitelistAdmin          = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	whitelistOwner          = testutils.TestAddress("whitelist-owner")
	whitelistKeeper         = testutils.TestAddress("whitelist-keeper")
	whitelistAdminRealm     = testing.NewUserRealm(whitelistAdmin)
	whitelistOwnerRealm     = testing.NewUserRealm(whitelistOwner)
	whitelistKeeperRealm    = testing.NewUserRealm(whitelistKeeper)
	whitelistOrderID        uint64
	whitelistCleanupOrderID uint64
	allowedPoolPath         string
	alternatePoolPath       string
)

func main(cur realm) {
	setupPoolWhitelistScenario(cur)
	rejectOrderWithoutWhitelistedPair(cur)
	rejectUnwhitelistedAlternateFee(cur)
	rejectRemovedPoolButAllowCancellation(cur)
	println("[SCENARIO] done")
}

func setupPoolWhitelistScenario(cur realm) {
	allowedPoolPath = pool.GetPoolPath(whitelistFooPath, whitelistBarPath, whitelistFee)
	alternatePoolPath = pool.GetPoolPath(whitelistFooPath, whitelistBarPath, alternateFee)

	testing.SetRealm(whitelistAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, whitelistKeeper)
	lo.SetExecutionFeeRate(cross(cur), 0)
	h.CreatePool(0, cur, whitelistFee)
	h.CreatePool(0, cur, alternateFee)
	h.Mint(0, cur, whitelistFee, "10000000")
	h.Mint(0, cur, alternateFee, "10000000")

	// Start with no allowed pool for this pair, then explicitly add only the
	// fee-500 pool once the rejection path is exercised.
	whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetLimit, allowedPoolPath)
	whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetLimit, alternatePoolPath)

	h.Fund(0, cur, whitelistFooPath, whitelistOwner, 5000)
	h.Fund(0, cur, whitelistBarPath, whitelistOwner, 5000)
	testing.SetRealm(whitelistOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), whitelistMaxApprove)
}

func rejectOrderWithoutWhitelistedPair(cur realm) {
	println("[SCENARIO] 1. Existing pools without a whitelist entry cannot accept a new order")

	ownerInputBefore := foo.BalanceOf(whitelistOwner)
	proxyInputBefore := foo.BalanceOf(lo.Address())
	allowanceBefore := foo.Allowance(whitelistOwner, lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-025]", func() {
		lo.CreateOrder(cross(cur), whitelistFooPath, whitelistBarPath, 1000, 900, 0, time.Now().Unix()+3600, whitelistFooPath)
	})

	h.Eq(ownerInputBefore, foo.BalanceOf(whitelistOwner))
	h.Eq(proxyInputBefore, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBefore, foo.Allowance(whitelistOwner, lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())

	testing.SetRealm(whitelistAdminRealm)
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetLimit, allowedPoolPath)
	h.Eq(true, whitelist.IsWhitelistedPool(whitelist.TargetLimit, allowedPoolPath))
	h.Eq(false, whitelist.IsWhitelistedPool(whitelist.TargetLimit, alternatePoolPath))
	testing.SetRealm(whitelistOwnerRealm)

	whitelistOrderID = lo.CreateOrder(cross(cur), whitelistFooPath, whitelistBarPath, 1000, 900, 0, time.Now().Unix()+3600, whitelistFooPath)
	h.Eq(uint64(1), whitelistOrderID)
	h.Eq(int64(1000), lo.GetOrder(whitelistOrderID).RemainingInput())
	whitelistCleanupOrderID = lo.CreateOrder(cross(cur), whitelistFooPath, whitelistBarPath, 100, 90, 0, time.Now().Unix()+300, whitelistFooPath)
	h.Eq(uint64(2), whitelistCleanupOrderID)
	println()
}

func rejectUnwhitelistedAlternateFee(cur realm) {
	println("[SCENARIO] 2. A live allowed pool does not authorize an unwhitelisted alternate fee tier")
	testing.SetRealm(whitelistKeeperRealm)

	ownerInputBefore := foo.BalanceOf(whitelistOwner)
	ownerOutputBefore := bar.BalanceOf(whitelistOwner)
	proxyInputBefore := foo.BalanceOf(lo.Address())
	proxyOutputBefore := bar.BalanceOf(lo.Address())
	alternateTickBefore := poolTick(alternatePoolPath)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-025]", func() {
		lo.ExecuteOrder(cross(cur), whitelistOrderID, 400, alternateFee, "0")
	})

	h.Eq(int64(0), lo.GetOrder(whitelistOrderID).FilledInput())
	h.Eq(int64(1000), lo.GetOrder(whitelistOrderID).RemainingInput())
	h.Eq(ownerInputBefore, foo.BalanceOf(whitelistOwner))
	h.Eq(ownerOutputBefore, bar.BalanceOf(whitelistOwner))
	h.Eq(proxyInputBefore, foo.BalanceOf(lo.Address()))
	h.Eq(proxyOutputBefore, bar.BalanceOf(lo.Address()))
	h.Eq(alternateTickBefore, poolTick(alternatePoolPath))
	h.Eq(true, whitelist.IsWhitelistedPool(whitelist.TargetLimit, allowedPoolPath))
	h.Eq(false, whitelist.IsWhitelistedPool(whitelist.TargetLimit, alternatePoolPath))

	actualInput, poolOutput := lo.ExecuteOrder(cross(cur), whitelistOrderID, 400, whitelistFee, "0")
	h.Eq(int64(400), actualInput)
	h.Ok(poolOutput > 0, "whitelisted pool must execute successfully")
	h.Eq(int64(400), lo.GetOrder(whitelistOrderID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(whitelistOrderID).RemainingInput())
	println()
}

func rejectRemovedPoolButAllowCancellation(cur realm) {
	println("[SCENARIO] 3. Removing a pool blocks fills but preserves cancellation and expiry cleanup")
	testing.SetRealm(whitelistAdminRealm)
	whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetLimit, allowedPoolPath)
	h.Eq(false, whitelist.IsWhitelistedPool(whitelist.TargetLimit, allowedPoolPath))

	testing.SetRealm(whitelistKeeperRealm)

	orderBefore := lo.GetOrder(whitelistOrderID)
	filledBefore := orderBefore.FilledInput()
	remainingBefore := orderBefore.RemainingInput()
	grossOutputBefore := orderBefore.GrossOutput()
	ownerInputBefore := foo.BalanceOf(whitelistOwner)
	ownerOutputBefore := bar.BalanceOf(whitelistOwner)
	proxyInputBefore := foo.BalanceOf(lo.Address())
	proxyOutputBefore := bar.BalanceOf(lo.Address())
	allowedTickBefore := poolTick(allowedPoolPath)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-025]", func() {
		lo.ExecuteOrder(cross(cur), whitelistOrderID, 100, whitelistFee, "0")
	})

	h.Eq(filledBefore, lo.GetOrder(whitelistOrderID).FilledInput())
	h.Eq(remainingBefore, lo.GetOrder(whitelistOrderID).RemainingInput())
	h.Eq(grossOutputBefore, lo.GetOrder(whitelistOrderID).GrossOutput())
	h.Eq(ownerInputBefore, foo.BalanceOf(whitelistOwner))
	h.Eq(ownerOutputBefore, bar.BalanceOf(whitelistOwner))
	h.Eq(proxyInputBefore, foo.BalanceOf(lo.Address()))
	h.Eq(proxyOutputBefore, bar.BalanceOf(lo.Address()))
	h.Eq(allowedTickBefore, poolTick(allowedPoolPath))

	testing.SetRealm(whitelistOwnerRealm)

	refund := lo.CancelOrder(cross(cur), whitelistOrderID)
	h.Eq(int64(600), refund)
	h.Eq(ownerInputBefore+refund, foo.BalanceOf(whitelistOwner))
	h.Eq(proxyInputBefore-refund, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(whitelistOrderID) == nil)
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	testing.SkipHeights(61)
	testing.SetRealm(whitelistKeeperRealm)

	ownerInputBeforeCleanup := foo.BalanceOf(whitelistOwner)
	proxyInputBeforeCleanup := foo.BalanceOf(lo.Address())
	h.Eq(int64(100), lo.GetOrder(whitelistCleanupOrderID).RemainingInput())

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(ownerInputBeforeCleanup+100, foo.BalanceOf(whitelistOwner))
	h.Eq(proxyInputBeforeCleanup-100, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(whitelistCleanupOrderID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(false, whitelist.IsWhitelistedPool(whitelist.TargetLimit, allowedPoolPath))
	println()
}

func poolTick(poolPath string) int32 {
	tick, err := pool.GetSlot0Tick(poolPath)
	if err != nil {
		panic(err.Error())
	}

	return tick
}

// Output:
// [SCENARIO] 1. Existing pools without a whitelist entry cannot accept a new order
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-025]"
//
// [SCENARIO] 2. A live allowed pool does not authorize an unwhitelisted alternate fee tier
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-025]"
//
// [SCENARIO] 3. Removing a pool blocks fills but preserves cancellation and expiry cleanup
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-025]"
//
// [SCENARIO] done
