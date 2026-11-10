// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/p/nt/grc20/v0"
	testutils "gno.land/p/nt/testutils/v0"

	_ "gno.land/r/gnoswap/common/v1"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/rbac/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/nt/grc20reg/v0"
)

func main(cur realm) {
	owner := testutils.TestAddress("shortfall-owner")
	cleaner := testutils.TestAddress("shortfall-cleaner")
	input, ledger := grc20.NewToken("Cleanup Input", "CLIN", 6, 0, cur)
	inputKey := grc20reg.Register(cross(cur), input, "")
	other, otherLedger := grc20.NewToken("Cleanup Other", "CLOTHER", 6, 1, cur)
	otherKey := grc20reg.Register(cross(cur), other, "")

	mustSucceed(ledger.Mint(owner, 300))
	mustSucceed(otherLedger.Mint(owner, 100))

	testing.SetRealm(testing.NewUserRealm(owner))
	approve(cross(cur), ledger, 300)
	approve(cross(cur), otherLedger, 100)

	expires := time.Now().Unix() + 600
	shortID := lo.CreateOrder(cross(cur), inputKey, otherKey, 200, 100, 0, expires)
	smallID := lo.CreateOrder(cross(cur), inputKey, otherKey, 100, 100, 0, expires)
	otherID := lo.CreateOrder(cross(cur), otherKey, inputKey, 100, 100, 0, expires)
	before := *lo.GetOrder(shortID)

	mustSucceed(ledger.Burn(lo.Address(), 150))
	testing.SkipHeights(121)
	testing.SetRealm(testing.NewUserRealm(cleaner))

	count, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 2)
	h.Eq(1, count)
	h.Eq(smallID, cursor)
	h.Eq(before, *lo.GetOrder(shortID))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(shortID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owner, shortID)))
	h.Eq(true, lo.GetOrder(smallID) == nil)
	h.Eq(int64(100), input.BalanceOf(owner))
	h.Eq(int64(50), input.BalanceOf(lo.Address()))
	println("shortfall preserved; smaller same-token refund completed; cursor advanced")

	count, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 2)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(otherID) == nil)
	h.Eq(int64(100), other.BalanceOf(owner))
	h.Eq(int64(0), other.BalanceOf(lo.Address()))
	println("other-token refund completed on next page")

	mustSucceed(ledger.Mint(lo.Address(), 150))
	count, cursor = lo.CleanupExpiredOrders(cross(cur), 0, 2)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(shortID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(int64(300), input.BalanceOf(owner))
	h.Eq(int64(0), input.BalanceOf(lo.Address()))
	h.Eq(int64(0), input.BalanceOf(cleaner))
	h.Eq(int64(0), other.BalanceOf(cleaner))

	count, cursor = lo.CleanupExpiredOrders(cross(cur), 0, 2)
	h.Eq(0, count)
	h.Eq(uint64(0), cursor)
	h.Eq(int64(300), input.BalanceOf(owner))
	println("restored escrow refunded exactly once on rescan")
}

func mustSucceed(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func approve(cur realm, ledger *grc20.PrivateLedger, amount int64) {
	mustSucceed(ledger.CallerTeller().Approve(0, cur, lo.Address(), amount))
}

// Output:
// shortfall preserved; smaller same-token refund completed; cursor advanced
// other-token refund completed on next page
// restored escrow refunded exactly once on rescan
