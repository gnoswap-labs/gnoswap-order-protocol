// PKGPATH: gno.land/r/demo/main

// DCA order - ClaimGroupOrders pagination with more orders than the batch
// cap (default maxClaimBatchSize 50, then 7). Pages follow the cursor in ID
// order; orders joining or cancelling between pages, including the order
// the cursor points at, are neither skipped nor paid twice; the last page
// returns cursor 0; every owner receives exactly its accrued output.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const orderCount = 62

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 10)
	h.SetProtocolFeeRate(0, cur, 50)

	println("[SCENARIO] 1. 62 orders join one group")

	orders := []*h.Order{}
	for i := 0; i < orderCount; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("u%02d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(100+i*37), 3))
	}

	g := h.ModelGroup(groupID)
	h.Eq(int64(orderCount), h.MustGroup(dca.GetGroup(groupID)).ActiveOrderCount())
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	println("[SCENARIO] 2. Default cap 50: maxOrderCount 100 is capped, the cursor continues")
	h.Eq(int64(50), h.Config().MaxClaimBatchSize())
	count, cursor := h.ClaimGroup(0, cur, groupID, 0, 100)
	h.Eq(50, count)
	h.Eq(orders[49].ID, cursor)

	// Between pages: a new order joins (higher ID) and order 55 cancels.
	testing.SetRealm(h.User("late"))
	late := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 999, 3)

	testing.SetRealm(testing.NewUserRealm(orders[54].Owner))
	h.Cancel(0, cur, orders[54])

	testing.SetRealm(h.KeeperRealm)
	count, cursor = h.ClaimGroup(0, cur, groupID, cursor, 100)
	h.Eq(orderCount-50-1, count) // 11 remaining are paid; the late order has nothing yet
	h.Eq(uint64(0), cursor)

	for _, o := range orders {
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
	}

	// A page past the end examines nothing; a zero page size is rejected.
	count, cursor = h.ClaimGroup(0, cur, groupID, late.ID, 10)
	h.Eq(0, count)
	h.Eq(uint64(0), cursor)
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.ClaimGroupOrders(cross(cur), groupID, 0, 0) })

	println("[SCENARIO] 3. Cap 7: round 2 in 9 pages; the cursor order cancels between pages")
	testing.SetRealm(h.AdminRealm)
	h.SetMaxClaimBatchSize(0, cur, 7)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	_, cursor = h.ClaimGroup(0, cur, groupID, 0, 100)
	h.Eq(orders[6].ID, cursor) // 7th active order
	testing.SetRealm(testing.NewUserRealm(orders[6].Owner))
	h.Cancel(0, cur, orders[6])
	testing.SetRealm(h.KeeperRealm)
	pages := 1 + h.ClaimGroupAll(0, cur, groupID, cursor, 100)
	h.Eq(9, pages) // 7 orders, then the 54 after the cursor in 8 pages

	for _, o := range orders {
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
	}

	println("[SCENARIO] 4. maxOrderCount 5 below the cap: round 3 in 13 pages, originals complete")
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	pages = h.ClaimGroupAll(0, cur, groupID, 0, 5)
	h.Eq(13, pages) // 60 originals left + late = 61 active orders

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "original orders completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
	}

	h.Ok(h.OrderExists(late.ID), "late order still running")

	ids, err := dca.GetOrderIDsByGroup(groupID, 0, 100)
	h.Ok(err == nil, "order IDs")
	h.Eq(h.JoinUint64s([]uint64{late.ID}), h.JoinUint64s(ids))

	println("[SCENARIO] 5. The late order finishes; one page completes it")
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	count, cursor = h.ClaimGroup(0, cur, groupID, 0, 5)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Ok(!h.OrderExists(late.ID), "late order completed")
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust, "orders", orderCount+1)

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. 62 orders join one group
// [SCENARIO] 2. Default cap 50: maxOrderCount 100 is capped, the cursor continues
// [SCENARIO] 3. Cap 7: round 2 in 9 pages; the cursor order cancels between pages
// [SCENARIO] 4. maxOrderCount 5 below the cap: round 3 in 13 pages, originals complete
// [SCENARIO] 5. The late order finishes; one page completes it
// [INFO] total out 223178 paid 223087 dust 91 orders 63
// [SCENARIO] done
