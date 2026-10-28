// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const fooPath = "gno.land/r/onbloc/foo.FOO"
const barPath = "gno.land/r/onbloc/bar.BAR"
const principal int64 = 100
const initialFunds int64 = 100000
const prefixSize = 128
const expiredSize = 8
const deletedID uint64 = 64

var owners = []address{
	testutils.TestAddress("prefix-alice"),
	testutils.TestAddress("prefix-bob"),
	testutils.TestAddress("prefix-carol"),
}

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	cleaner := testutils.TestAddress("prefix-cleaner")

	testing.SetRealm(testing.NewUserRealm(admin))
	lo.SetMaxCleanupBatch(cross(cur), 16)

	for _, owner := range owners {
		foo.Transfer(cross(cur), owner, initialFunds)
	}

	createdAt := time.Now().Unix()

	for i := 0; i < prefixSize+expiredSize; i++ {
		owner := owners[i%len(owners)]
		testing.SetRealm(testing.NewUserRealm(owner))
		foo.Approve(cross(cur), lo.Address(), principal)

		expires := int64(0)
		if i >= prefixSize {
			expires = createdAt + 600
		} else if i%2 == 0 {
			expires = createdAt + 3600
		}

		id := lo.CreateOrder(cross(cur), fooPath, barPath, principal, 90, 0, expires)
		eq(uint64(i+1), id)
	}

	testing.SetRealm(testing.NewUserRealm(owners[(int(deletedID)-1)%len(owners)]))
	eq(principal, lo.CancelOrder(cross(cur), deletedID))
	testing.SkipHeights(121)
	println("[SCENARIO] Bounded cleanup advances through a large live prefix to an expired suffix without skipping owners or deleted IDs")
	println("[INFO] submitted", prefixSize+expiredSize, "pre-cancelled ID", deletedID, "live prefix", prefixSize-1, "expired suffix", expiredSize, "configured scan batch", lo.GetConfig().MaxCleanupBatch())

	cursor := uint64(0)
	refunded := 0

	for page := 1; ; page++ {
		// Build the expected page from submitted IDs, independently of stored trees.
		scanned, expectedRefunds := 0, 0

		last, next := uint64(0), uint64(0)
		for id := cursor + 1; id <= uint64(prefixSize+expiredSize); id++ {
			if id == deletedID {
				continue
			}

			if scanned == 16 {
				next = last
				break
			}

			scanned++

			last = id
			if id > uint64(prefixSize) {
				expectedRefunds++
			}
		}

		testing.SetRealm(testing.NewUserRealm(cleaner))

		count, actualCursor := lo.CleanupExpiredOrders(cross(cur), cursor, 999)
		eq(expectedRefunds, count)
		eq(next, actualCursor)

		refunded += count
		if page <= 7 {
			eq(0, count)

			if actualCursor == 0 || actualCursor <= cursor {
				panic("an all-live page must still advance rather than terminate the cleanup scan")
			}
		}

		assertPrefixState(last)
		println("[INFO] cleanup page", page, "last examined", last, "refunded", count, "cursor", actualCursor, "remaining orders", lo.GetOrders().Size(), "FOO custody", foo.BalanceOf(lo.Address()))

		cursor = actualCursor
		if cursor == 0 {
			eq(9, page)
			break
		}

		if page > 9 {
			panic("bounded cleanup failed to reach the expired suffix")
		}
	}

	eq(expiredSize, refunded)
	eq(prefixSize-1, lo.GetOrders().Size())
	eq(int64(0), foo.BalanceOf(cleaner))
	eq(int64(0), bar.BalanceOf(cleaner))
	println("[RESULT] expired suffix refunded exactly once", refunded, "surviving future/no-expiry orders", lo.GetOrders().Size(), "FOO custody", foo.BalanceOf(lo.Address()), "owner balances", foo.BalanceOf(owners[0]), foo.BalanceOf(owners[1]), foo.BalanceOf(owners[2]))
}

func assertPrefixState(lastExamined uint64) {
	var held [3]int64

	live := 0

	for id := uint64(1); id <= uint64(prefixSize+expiredSize); id++ {
		owner := int(id-1) % len(owners)
		removed := id == deletedID || (id > uint64(prefixSize) && id <= lastExamined)

		order := lo.GetOrder(id)
		if removed {
			eq(true, order == nil)
			eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
			eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[owner], id)))

			continue
		}

		if order == nil {
			panic("cleanup skipped or removed the wrong submitted order")
		}

		live++
		held[owner] += principal
		eq(owners[owner], order.Owner())
		eq(principal, order.RemainingInput())
		eq(int64(0), order.FilledInput())
		eq(int64(0), order.RefundedInput())
		eq(true, lo.GetOrders().Has(plimit.OrderKey(id)))
		eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[owner], id)))

		if id > uint64(prefixSize) {
			eq(plimit.OrderStatusExpired, order.Status(time.Now().Unix()))
		} else {
			eq(plimit.OrderStatusOpen, order.Status(time.Now().Unix()))
		}
	}

	for i, owner := range owners {
		eq(initialFunds-held[i], foo.BalanceOf(owner))
		eq(int64(0), bar.BalanceOf(owner))
	}

	eq(live, lo.GetOrders().Size())
	eq(live, lo.GetOrdersByOwner().Size())
	eq(int64(live)*principal, foo.BalanceOf(lo.Address()))
	eq(int64(0), bar.BalanceOf(lo.Address()))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(fooPath))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Bounded cleanup advances through a large live prefix to an expired suffix without skipping owners or deleted IDs
// [INFO] submitted 136 pre-cancelled ID 64 live prefix 127 expired suffix 8 configured scan batch 16
// [INFO] cleanup page 1 last examined 16 refunded 0 cursor 16 remaining orders 135 FOO custody 13500
// [INFO] cleanup page 2 last examined 32 refunded 0 cursor 32 remaining orders 135 FOO custody 13500
// [INFO] cleanup page 3 last examined 48 refunded 0 cursor 48 remaining orders 135 FOO custody 13500
// [INFO] cleanup page 4 last examined 65 refunded 0 cursor 65 remaining orders 135 FOO custody 13500
// [INFO] cleanup page 5 last examined 81 refunded 0 cursor 81 remaining orders 135 FOO custody 13500
// [INFO] cleanup page 6 last examined 97 refunded 0 cursor 97 remaining orders 135 FOO custody 13500
// [INFO] cleanup page 7 last examined 113 refunded 0 cursor 113 remaining orders 135 FOO custody 13500
// [INFO] cleanup page 8 last examined 129 refunded 1 cursor 129 remaining orders 134 FOO custody 13400
// [INFO] cleanup page 9 last examined 136 refunded 7 cursor 0 remaining orders 127 FOO custody 12700
// [RESULT] expired suffix refunded exactly once 8 surviving future/no-expiry orders 127 FOO custody 12700 owner balances 95800 95700 95800
