// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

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
	cleaner := setupCleanupScanLimit(cur)
	createCleanupScanOrders(cur)
	refunded := scanCleanupPages(cur, cleaner)
	verifyCleanupScanFinalState(refunded)
	println("[SCENARIO] done")
}
func setupCleanupScanLimit(cur realm) address {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	cleaner := testutils.TestAddress("prefix-cleaner")

	testing.SetRealm(testing.NewUserRealm(admin))
	h.CreatePool(0, cur, 500)
	lo.SetMaxCleanupBatchSize(cross(cur), 16)
	h.RegisterName(admin, "admin")
	h.RegisterName(owners[0], "alice")
	h.RegisterName(owners[1], "bob")
	h.RegisterName(owners[2], "carol")
	h.RegisterName(cleaner, "outsider")
	h.PrintConfig()

	return cleaner
}

func createCleanupScanOrders(cur realm) {
	println("[SCENARIO] 1. Three owners submit a future-expiring prefix and an expired suffix")

	for _, owner := range owners {
		foo.Transfer(cross(cur), owner, initialFunds)
	}

	createdAt := time.Now().Unix()

	for i := 0; i < prefixSize+expiredSize; i++ {
		owner := owners[i%len(owners)]
		testing.SetRealm(testing.NewUserRealm(owner))
		foo.Approve(cross(cur), lo.Address(), principal)

		expires := createdAt + 86400
		if i >= prefixSize {
			expires = createdAt + 600
		}

		// Bulk fixture creation is summarized below; cleanup is the action under test.
		id := lo.CreateOrder(cross(cur), fooPath, barPath, principal, 90, 0, expires, fooPath)
		h.Eq(uint64(i+1), id)
	}

	h.Info("Seeded the cleanup scan with future and expired orders")
	h.Detail("submitted orders", prefixSize+expiredSize)
	h.Detail("principal per order", h.Amount(principal, fooPath))
	h.PrintEscrow()

	println()
}

func scanCleanupPages(cur realm, cleaner address) int {
	println("[SCENARIO] 2. The bounded scan advances through live orders and a deleted ID")
	testing.SetRealm(testing.NewUserRealm(owners[(int(deletedID)-1)%len(owners)]))
	h.Eq(principal, h.Cancel(0, cur, deletedID))
	testing.SkipHeights(121)
	h.Info("submitted cleanup set")
	h.Detail("total orders submitted", prefixSize+expiredSize)
	h.Detail("live prefix length", prefixSize-1)
	h.Detail("expired suffix length", expiredSize)
	h.PrintOrder(1)
	h.PrintOrder(uint64(prefixSize + 1))
	h.PrintOrder(uint64(prefixSize + expiredSize))
	println()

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

		count, actualCursor := h.Cleanup(0, cur, cursor, 999)
		h.Eq(expectedRefunds, count)
		h.Eq(next, actualCursor)

		refunded += count
		if page <= 7 {
			h.Eq(0, count)

			if actualCursor == 0 || actualCursor <= cursor {
				panic("an all-live page must still advance rather than terminate the cleanup scan")
			}
		}

		assertPrefixState(last)
		h.Info("bounded scan page checked against submitted IDs")
		h.Detail("page", page)
		h.Detail("last examined order ID", last)

		cursor = actualCursor
		if cursor == 0 {
			h.Eq(9, page)
			break
		}

		if page > 9 {
			panic("bounded cleanup failed to reach the expired suffix")
		}
	}

	println()

	return refunded
}

func verifyCleanupScanFinalState(refunded int) {
	println("[SCENARIO] 3. The expired suffix is refunded exactly once and future orders survive")
	h.Eq(expiredSize, refunded)
	h.Eq(prefixSize-1, lo.GetOrders().Size())
	h.Eq(int64(0), foo.BalanceOf(testutils.TestAddress("prefix-cleaner")))
	h.Eq(int64(0), bar.BalanceOf(testutils.TestAddress("prefix-cleaner")))
	h.PrintOrder(1)
	h.PrintOrder(deletedID)
	h.PrintOrder(uint64(prefixSize + expiredSize))
	h.Info("cleanup final state")
	h.Detail("expired orders refunded", refunded)
	h.Detail("surviving future orders", lo.GetOrders().Size())
	h.Detail("owner 1 FOO balance", foo.BalanceOf(owners[0]))
	h.Detail("owner 2 FOO balance", foo.BalanceOf(owners[1]))
	h.Detail("owner 3 FOO balance", foo.BalanceOf(owners[2]))
	println()
}

func assertPrefixState(lastExamined uint64) {
	var held [3]int64

	live := 0

	for id := uint64(1); id <= uint64(prefixSize+expiredSize); id++ {
		owner := int(id-1) % len(owners)
		removed := id == deletedID || (id > uint64(prefixSize) && id <= lastExamined)

		order := lo.GetOrder(id)
		if removed {
			h.Eq(true, order == nil)
			h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
			h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[owner], id)))

			continue
		}

		if order == nil {
			panic("cleanup skipped or removed the wrong submitted order")
		}

		live++
		held[owner] += principal
		h.Eq(owners[owner], order.Owner())
		h.Eq(principal, order.RemainingInput())
		h.Eq(int64(0), order.FilledInput())
		h.Eq(int64(0), order.RefundedInput())
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(id)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[owner], id)))

		if id > uint64(prefixSize) {
			h.Eq(plimit.OrderStatusExpired, order.Status(time.Now().Unix()))
		} else {
			h.Eq(plimit.OrderStatusOpen, order.Status(time.Now().Unix()))
		}
	}

	for i, owner := range owners {
		h.Eq(initialFunds-held[i], foo.BalanceOf(owner))
		h.Eq(int64(0), bar.BalanceOf(owner))
	}

	h.Eq(live, lo.GetOrders().Size())
	h.Eq(live, lo.GetOrdersByOwner().Size())
	h.Eq(int64(live)*principal, foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 16 orders examined per page
// [SCENARIO] 1. Three owners submit a future-expiring prefix and an expired suffix
// [INFO] Seeded the cleanup scan with future and expired orders
//     submitted orders: 136
//     principal per order: 100 FOO
//     escrow  : 13600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. The bounded scan advances through live orders and a deleted ID
// [INFO] CancelOrder #64 by alice
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #64 removed
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] submitted cleanup set
//     total orders submitted: 136
//     live prefix length: 127
//     expired suffix length: 8
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 135 global, 135 owner entries
//     order   : #129 by carol, FOO -> BAR, EXPIRED
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 135 global, 135 owner entries
//     order   : #136 by alice, FOO -> BAR, EXPIRED
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 135 global, 135 owner entries
//
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #0, requested 999 orders
//     result  : 0 orders refunded, next cursor 16
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 1
//     last examined order ID: 16
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #16, requested 999 orders
//     result  : 0 orders refunded, next cursor 32
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 2
//     last examined order ID: 32
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #32, requested 999 orders
//     result  : 0 orders refunded, next cursor 48
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 3
//     last examined order ID: 48
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #48, requested 999 orders
//     result  : 0 orders refunded, next cursor 65
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 4
//     last examined order ID: 65
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #65, requested 999 orders
//     result  : 0 orders refunded, next cursor 81
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 5
//     last examined order ID: 81
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #81, requested 999 orders
//     result  : 0 orders refunded, next cursor 97
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 6
//     last examined order ID: 97
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #97, requested 999 orders
//     result  : 0 orders refunded, next cursor 113
//     indexes : 135 global, 135 owner entries
//     escrow  : 13500 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 7
//     last examined order ID: 113
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #113, requested 999 orders
//     result  : 1 orders refunded, next cursor 129
//     indexes : 134 global, 134 owner entries
//     escrow  : 13400 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 8
//     last examined order ID: 129
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #129, requested 999 orders
//     result  : 7 orders refunded, next cursor 0
//     indexes : 127 global, 127 owner entries
//     escrow  : 12700 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] bounded scan page checked against submitted IDs
//     page    : 9
//     last examined order ID: 136
//
// [SCENARIO] 3. The expired suffix is refunded exactly once and future orders survive
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 127 global, 127 owner entries
//     order   : #64 removed
//     indexes : 127 global, 127 owner entries
//     order   : #136 removed
//     indexes : 127 global, 127 owner entries
// [INFO] cleanup final state
//     expired orders refunded: 8
//     surviving future orders: 127
//     owner 1 FOO balance: 95800
//     owner 2 FOO balance: 95700
//     owner 3 FOO balance: 95800
//
// [SCENARIO] done
