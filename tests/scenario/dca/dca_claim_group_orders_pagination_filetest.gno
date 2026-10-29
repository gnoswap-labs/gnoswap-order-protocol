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

var (
	groupID = h.FooBar(h.Minute)

	orders []*h.Order
	late   *h.Order
)

func main(cur realm) {
	setup(cur)
	createOrdersAndRunRoundOne(cur)
	claimRoundOneWithDefaultCap(cur)
	claimRoundTwoWithCapSeven(cur)
	claimRoundThreeInPagesOfFive(cur)
	finishLateOrder(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 50)
	println()
}

func createOrdersAndRunRoundOne(cur realm) {
	println("[SCENARIO] 1. 62 orders join one group")

	for i := 0; i < orderCount; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("u%02d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(100+i*37), 3))
	}

	activeOrderCount := h.MustGroup(dca.GetGroup(groupID)).ActiveOrderCount()
	h.Eq(int64(orderCount), activeOrderCount)
	h.Info(ufmt.Sprintf("Group FOO>BAR:60:0 has %d active orders", activeOrderCount))

	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	println()
}

func claimRoundOneWithDefaultCap(cur realm) {
	println("[SCENARIO] 2. Default cap 50: maxOrderCount 100 is capped, the cursor continues")
	h.Eq(int64(50), h.Config().MaxClaimBatchSize())
	h.Info(ufmt.Sprintf("Max claim batch size is %d", h.Config().MaxClaimBatchSize()))

	count, cursor := h.ClaimGroup(0, cur, groupID, 0, 100)
	h.Eq(50, count)
	h.Eq(orders[49].ID, cursor)

	// Between pages: a new order joins (higher ID) and order 55 cancels.
	testing.SetRealm(h.User("late"))
	late = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 999, 3)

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

	h.Info("ClaimGroupOrders FOO>BAR:60:0 by keeper")
	h.Detail("input", "startAfterID 0, maxCount 0")
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.ClaimGroupOrders(cross(cur), groupID, 0, 0) })
	println()
}

func claimRoundTwoWithCapSeven(cur realm) {
	println("[SCENARIO] 3. Cap 7: round 2 in 9 pages; the cursor order cancels between pages")
	testing.SetRealm(h.AdminRealm)
	h.SetMaxClaimBatchSize(0, cur, 7)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	_, cursor := h.ClaimGroup(0, cur, groupID, 0, 100)
	h.Eq(orders[6].ID, cursor) // 7th active order
	testing.SetRealm(testing.NewUserRealm(orders[6].Owner))
	h.Cancel(0, cur, orders[6])
	testing.SetRealm(h.KeeperRealm)
	pages := 1 + h.ClaimGroupAll(0, cur, groupID, cursor, 100)
	h.Eq(9, pages) // 7 orders, then the 54 after the cursor in 8 pages
	h.Info(ufmt.Sprintf("Round 2 claimed in %d pages", pages))

	for _, o := range orders {
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
	}

	println()
}

func claimRoundThreeInPagesOfFive(cur realm) {
	println("[SCENARIO] 4. maxOrderCount 5 below the cap: round 3 in 13 pages, originals complete")
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	pages := h.ClaimGroupAll(0, cur, groupID, 0, 5)
	h.Eq(13, pages) // 60 originals left + late = 61 active orders
	h.Info(ufmt.Sprintf("Round 3 claimed in %d pages", pages))

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "original orders completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
	}

	h.Ok(h.OrderExists(late.ID), "late order still running")

	orderIDs := h.JoinUint64s(dca.GetOrderIDsByGroup(groupID, 0, 100))
	h.Eq(h.JoinUint64s([]uint64{late.ID}), orderIDs)
	h.Info("GetOrderIDsByGroup FOO>BAR:60:0")
	h.Detail("result", "orders "+orderIDs+" (only the late order is left)")
	println()
}

func finishLateOrder(cur realm) {
	println("[SCENARIO] 5. The late order finishes; one page completes it")

	g := h.ModelGroup(groupID)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	count, cursor := h.ClaimGroup(0, cur, groupID, 0, 5)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Ok(!h.OrderExists(late.ID), "late order completed")
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	h.Info(ufmt.Sprintf("Total: %d orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow", orderCount+1, g.TotalOut, h.TotalPaid(h.BarPath), dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 50 bps
//
// [SCENARIO] 1. 62 orders join one group
// [INFO] CreateOrder by u0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 300 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 300 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 137 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 411 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 711 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 174 FOO per round, 3 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-3, deposit 522 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 1233 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 211 FOO per round, 3 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 1-3, deposit 633 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 1866 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 248 FOO per round, 3 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 1-3, deposit 744 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 2610 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 285 FOO per round, 3 rounds
//     order   : #6 in FOO>BAR:60:0, rounds 1-3, deposit 855 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3465 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u6
//     input   : FOO -> BAR, interval 60s, slot offset 0, 322 FOO per round, 3 rounds
//     order   : #7 in FOO>BAR:60:0, rounds 1-3, deposit 966 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 4431 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u7
//     input   : FOO -> BAR, interval 60s, slot offset 0, 359 FOO per round, 3 rounds
//     order   : #8 in FOO>BAR:60:0, rounds 1-3, deposit 1077 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 5508 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u8
//     input   : FOO -> BAR, interval 60s, slot offset 0, 396 FOO per round, 3 rounds
//     order   : #9 in FOO>BAR:60:0, rounds 1-3, deposit 1188 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 6696 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u9
//     input   : FOO -> BAR, interval 60s, slot offset 0, 433 FOO per round, 3 rounds
//     order   : #10 in FOO>BAR:60:0, rounds 1-3, deposit 1299 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 7995 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u10
//     input   : FOO -> BAR, interval 60s, slot offset 0, 470 FOO per round, 3 rounds
//     order   : #11 in FOO>BAR:60:0, rounds 1-3, deposit 1410 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 9405 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u11
//     input   : FOO -> BAR, interval 60s, slot offset 0, 507 FOO per round, 3 rounds
//     order   : #12 in FOO>BAR:60:0, rounds 1-3, deposit 1521 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 10926 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u12
//     input   : FOO -> BAR, interval 60s, slot offset 0, 544 FOO per round, 3 rounds
//     order   : #13 in FOO>BAR:60:0, rounds 1-3, deposit 1632 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 12558 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u13
//     input   : FOO -> BAR, interval 60s, slot offset 0, 581 FOO per round, 3 rounds
//     order   : #14 in FOO>BAR:60:0, rounds 1-3, deposit 1743 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 14301 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u14
//     input   : FOO -> BAR, interval 60s, slot offset 0, 618 FOO per round, 3 rounds
//     order   : #15 in FOO>BAR:60:0, rounds 1-3, deposit 1854 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 16155 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u15
//     input   : FOO -> BAR, interval 60s, slot offset 0, 655 FOO per round, 3 rounds
//     order   : #16 in FOO>BAR:60:0, rounds 1-3, deposit 1965 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 18120 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u16
//     input   : FOO -> BAR, interval 60s, slot offset 0, 692 FOO per round, 3 rounds
//     order   : #17 in FOO>BAR:60:0, rounds 1-3, deposit 2076 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 20196 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u17
//     input   : FOO -> BAR, interval 60s, slot offset 0, 729 FOO per round, 3 rounds
//     order   : #18 in FOO>BAR:60:0, rounds 1-3, deposit 2187 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 22383 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u18
//     input   : FOO -> BAR, interval 60s, slot offset 0, 766 FOO per round, 3 rounds
//     order   : #19 in FOO>BAR:60:0, rounds 1-3, deposit 2298 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 24681 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u19
//     input   : FOO -> BAR, interval 60s, slot offset 0, 803 FOO per round, 3 rounds
//     order   : #20 in FOO>BAR:60:0, rounds 1-3, deposit 2409 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 27090 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u20
//     input   : FOO -> BAR, interval 60s, slot offset 0, 840 FOO per round, 3 rounds
//     order   : #21 in FOO>BAR:60:0, rounds 1-3, deposit 2520 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 29610 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u21
//     input   : FOO -> BAR, interval 60s, slot offset 0, 877 FOO per round, 3 rounds
//     order   : #22 in FOO>BAR:60:0, rounds 1-3, deposit 2631 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 32241 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u22
//     input   : FOO -> BAR, interval 60s, slot offset 0, 914 FOO per round, 3 rounds
//     order   : #23 in FOO>BAR:60:0, rounds 1-3, deposit 2742 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 34983 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u23
//     input   : FOO -> BAR, interval 60s, slot offset 0, 951 FOO per round, 3 rounds
//     order   : #24 in FOO>BAR:60:0, rounds 1-3, deposit 2853 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 37836 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u24
//     input   : FOO -> BAR, interval 60s, slot offset 0, 988 FOO per round, 3 rounds
//     order   : #25 in FOO>BAR:60:0, rounds 1-3, deposit 2964 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 40800 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u25
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1025 FOO per round, 3 rounds
//     order   : #26 in FOO>BAR:60:0, rounds 1-3, deposit 3075 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 43875 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u26
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1062 FOO per round, 3 rounds
//     order   : #27 in FOO>BAR:60:0, rounds 1-3, deposit 3186 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 47061 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u27
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1099 FOO per round, 3 rounds
//     order   : #28 in FOO>BAR:60:0, rounds 1-3, deposit 3297 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 50358 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u28
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1136 FOO per round, 3 rounds
//     order   : #29 in FOO>BAR:60:0, rounds 1-3, deposit 3408 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 53766 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u29
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1173 FOO per round, 3 rounds
//     order   : #30 in FOO>BAR:60:0, rounds 1-3, deposit 3519 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 57285 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u30
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1210 FOO per round, 3 rounds
//     order   : #31 in FOO>BAR:60:0, rounds 1-3, deposit 3630 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 60915 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u31
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1247 FOO per round, 3 rounds
//     order   : #32 in FOO>BAR:60:0, rounds 1-3, deposit 3741 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 64656 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u32
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1284 FOO per round, 3 rounds
//     order   : #33 in FOO>BAR:60:0, rounds 1-3, deposit 3852 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 68508 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u33
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1321 FOO per round, 3 rounds
//     order   : #34 in FOO>BAR:60:0, rounds 1-3, deposit 3963 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 72471 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u34
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1358 FOO per round, 3 rounds
//     order   : #35 in FOO>BAR:60:0, rounds 1-3, deposit 4074 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 76545 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u35
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1395 FOO per round, 3 rounds
//     order   : #36 in FOO>BAR:60:0, rounds 1-3, deposit 4185 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 80730 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u36
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1432 FOO per round, 3 rounds
//     order   : #37 in FOO>BAR:60:0, rounds 1-3, deposit 4296 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 85026 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u37
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1469 FOO per round, 3 rounds
//     order   : #38 in FOO>BAR:60:0, rounds 1-3, deposit 4407 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 89433 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u38
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1506 FOO per round, 3 rounds
//     order   : #39 in FOO>BAR:60:0, rounds 1-3, deposit 4518 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 93951 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u39
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1543 FOO per round, 3 rounds
//     order   : #40 in FOO>BAR:60:0, rounds 1-3, deposit 4629 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 98580 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u40
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1580 FOO per round, 3 rounds
//     order   : #41 in FOO>BAR:60:0, rounds 1-3, deposit 4740 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 103320 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u41
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1617 FOO per round, 3 rounds
//     order   : #42 in FOO>BAR:60:0, rounds 1-3, deposit 4851 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 108171 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u42
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1654 FOO per round, 3 rounds
//     order   : #43 in FOO>BAR:60:0, rounds 1-3, deposit 4962 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 113133 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u43
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1691 FOO per round, 3 rounds
//     order   : #44 in FOO>BAR:60:0, rounds 1-3, deposit 5073 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 118206 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u44
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1728 FOO per round, 3 rounds
//     order   : #45 in FOO>BAR:60:0, rounds 1-3, deposit 5184 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 123390 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u45
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1765 FOO per round, 3 rounds
//     order   : #46 in FOO>BAR:60:0, rounds 1-3, deposit 5295 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 128685 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u46
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1802 FOO per round, 3 rounds
//     order   : #47 in FOO>BAR:60:0, rounds 1-3, deposit 5406 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 134091 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u47
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1839 FOO per round, 3 rounds
//     order   : #48 in FOO>BAR:60:0, rounds 1-3, deposit 5517 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 139608 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u48
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1876 FOO per round, 3 rounds
//     order   : #49 in FOO>BAR:60:0, rounds 1-3, deposit 5628 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 145236 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u49
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1913 FOO per round, 3 rounds
//     order   : #50 in FOO>BAR:60:0, rounds 1-3, deposit 5739 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 150975 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u50
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1950 FOO per round, 3 rounds
//     order   : #51 in FOO>BAR:60:0, rounds 1-3, deposit 5850 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 156825 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u51
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1987 FOO per round, 3 rounds
//     order   : #52 in FOO>BAR:60:0, rounds 1-3, deposit 5961 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 162786 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u52
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2024 FOO per round, 3 rounds
//     order   : #53 in FOO>BAR:60:0, rounds 1-3, deposit 6072 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 168858 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u53
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2061 FOO per round, 3 rounds
//     order   : #54 in FOO>BAR:60:0, rounds 1-3, deposit 6183 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 175041 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u54
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2098 FOO per round, 3 rounds
//     order   : #55 in FOO>BAR:60:0, rounds 1-3, deposit 6294 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 181335 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u55
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2135 FOO per round, 3 rounds
//     order   : #56 in FOO>BAR:60:0, rounds 1-3, deposit 6405 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 187740 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u56
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2172 FOO per round, 3 rounds
//     order   : #57 in FOO>BAR:60:0, rounds 1-3, deposit 6516 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 194256 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u57
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2209 FOO per round, 3 rounds
//     order   : #58 in FOO>BAR:60:0, rounds 1-3, deposit 6627 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 200883 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u58
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2246 FOO per round, 3 rounds
//     order   : #59 in FOO>BAR:60:0, rounds 1-3, deposit 6738 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 207621 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u59
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2283 FOO per round, 3 rounds
//     order   : #60 in FOO>BAR:60:0, rounds 1-3, deposit 6849 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 214470 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u60
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2320 FOO per round, 3 rounds
//     order   : #61 in FOO>BAR:60:0, rounds 1-3, deposit 6960 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 221430 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u61
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2357 FOO per round, 3 rounds
//     order   : #62 in FOO>BAR:60:0, rounds 1-3, deposit 7071 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 228501 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Group FOO>BAR:60:0 has 62 active orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 76167, amountOutMin 75787
//     round   : 1, sold 76167 FOO, swap out 75787 BAR, router fee 113 BAR, execution fee 378 BAR
//     orders  : receive 75409 BAR, next round at 1234567980
//     escrow  : 152334 FOO, 75409 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Default cap 50: maxOrderCount 100 is capped, the cursor continues
// [INFO] Max claim batch size is 50
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 100
//     result  : examined 50, claimed 50, next cursor 50
//     order #1: 99 BAR to u0, 99 BAR claimed in total, active, logs rounds 1-3
//     order #2: 135 BAR to u1, 135 BAR claimed in total, active, logs rounds 1-3
//     order #3: 172 BAR to u2, 172 BAR claimed in total, active, logs rounds 1-3
//     order #4: 208 BAR to u3, 208 BAR claimed in total, active, logs rounds 1-3
//     order #5: 245 BAR to u4, 245 BAR claimed in total, active, logs rounds 1-3
//     order #6: 282 BAR to u5, 282 BAR claimed in total, active, logs rounds 1-3
//     order #7: 318 BAR to u6, 318 BAR claimed in total, active, logs rounds 1-3
//     order #8: 355 BAR to u7, 355 BAR claimed in total, active, logs rounds 1-3
//     order #9: 392 BAR to u8, 392 BAR claimed in total, active, logs rounds 1-3
//     order #10: 428 BAR to u9, 428 BAR claimed in total, active, logs rounds 1-3
//     order #11: 465 BAR to u10, 465 BAR claimed in total, active, logs rounds 1-3
//     order #12: 501 BAR to u11, 501 BAR claimed in total, active, logs rounds 1-3
//     order #13: 538 BAR to u12, 538 BAR claimed in total, active, logs rounds 1-3
//     order #14: 575 BAR to u13, 575 BAR claimed in total, active, logs rounds 1-3
//     order #15: 611 BAR to u14, 611 BAR claimed in total, active, logs rounds 1-3
//     order #16: 648 BAR to u15, 648 BAR claimed in total, active, logs rounds 1-3
//     order #17: 685 BAR to u16, 685 BAR claimed in total, active, logs rounds 1-3
//     order #18: 721 BAR to u17, 721 BAR claimed in total, active, logs rounds 1-3
//     order #19: 758 BAR to u18, 758 BAR claimed in total, active, logs rounds 1-3
//     order #20: 795 BAR to u19, 795 BAR claimed in total, active, logs rounds 1-3
//     order #21: 831 BAR to u20, 831 BAR claimed in total, active, logs rounds 1-3
//     order #22: 868 BAR to u21, 868 BAR claimed in total, active, logs rounds 1-3
//     order #23: 904 BAR to u22, 904 BAR claimed in total, active, logs rounds 1-3
//     order #24: 941 BAR to u23, 941 BAR claimed in total, active, logs rounds 1-3
//     order #25: 978 BAR to u24, 978 BAR claimed in total, active, logs rounds 1-3
//     order #26: 1014 BAR to u25, 1014 BAR claimed in total, active, logs rounds 1-3
//     order #27: 1051 BAR to u26, 1051 BAR claimed in total, active, logs rounds 1-3
//     order #28: 1088 BAR to u27, 1088 BAR claimed in total, active, logs rounds 1-3
//     order #29: 1124 BAR to u28, 1124 BAR claimed in total, active, logs rounds 1-3
//     order #30: 1161 BAR to u29, 1161 BAR claimed in total, active, logs rounds 1-3
//     order #31: 1197 BAR to u30, 1197 BAR claimed in total, active, logs rounds 1-3
//     order #32: 1234 BAR to u31, 1234 BAR claimed in total, active, logs rounds 1-3
//     order #33: 1271 BAR to u32, 1271 BAR claimed in total, active, logs rounds 1-3
//     order #34: 1307 BAR to u33, 1307 BAR claimed in total, active, logs rounds 1-3
//     order #35: 1344 BAR to u34, 1344 BAR claimed in total, active, logs rounds 1-3
//     order #36: 1381 BAR to u35, 1381 BAR claimed in total, active, logs rounds 1-3
//     order #37: 1417 BAR to u36, 1417 BAR claimed in total, active, logs rounds 1-3
//     order #38: 1454 BAR to u37, 1454 BAR claimed in total, active, logs rounds 1-3
//     order #39: 1491 BAR to u38, 1491 BAR claimed in total, active, logs rounds 1-3
//     order #40: 1527 BAR to u39, 1527 BAR claimed in total, active, logs rounds 1-3
//     order #41: 1564 BAR to u40, 1564 BAR claimed in total, active, logs rounds 1-3
//     order #42: 1600 BAR to u41, 1600 BAR claimed in total, active, logs rounds 1-3
//     order #43: 1637 BAR to u42, 1637 BAR claimed in total, active, logs rounds 1-3
//     order #44: 1674 BAR to u43, 1674 BAR claimed in total, active, logs rounds 1-3
//     order #45: 1710 BAR to u44, 1710 BAR claimed in total, active, logs rounds 1-3
//     order #46: 1747 BAR to u45, 1747 BAR claimed in total, active, logs rounds 1-3
//     order #47: 1784 BAR to u46, 1784 BAR claimed in total, active, logs rounds 1-3
//     order #48: 1820 BAR to u47, 1820 BAR claimed in total, active, logs rounds 1-3
//     order #49: 1857 BAR to u48, 1857 BAR claimed in total, active, logs rounds 1-3
//     order #50: 1893 BAR to u49, 1893 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 152334 FOO, 25609 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by late
//     input   : FOO -> BAR, interval 60s, slot offset 0, 999 FOO per round, 3 rounds
//     order   : #63 in FOO>BAR:60:0, rounds 2-4, deposit 2997 FOO, next round at 1234567980
//     logs    : rounds 2-4
//     escrow  : 155331 FOO, 25609 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #55 by u54
//     refund  : 4196 FOO
//     paid    : 2077 BAR to u54, 2077 BAR claimed in total, completed
//     escrow  : 151135 FOO, 23532 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 50, maxCount 100
//     result  : examined 12, claimed 11, next cursor 0
//     order #51: 1930 BAR to u50, 1930 BAR claimed in total, active, logs rounds 1-3
//     order #52: 1967 BAR to u51, 1967 BAR claimed in total, active, logs rounds 1-3
//     order #53: 2003 BAR to u52, 2003 BAR claimed in total, active, logs rounds 1-3
//     order #54: 2040 BAR to u53, 2040 BAR claimed in total, active, logs rounds 1-3
//     order #56: 2113 BAR to u55, 2113 BAR claimed in total, active, logs rounds 1-3
//     order #57: 2150 BAR to u56, 2150 BAR claimed in total, active, logs rounds 1-3
//     order #58: 2187 BAR to u57, 2187 BAR claimed in total, active, logs rounds 1-3
//     order #59: 2223 BAR to u58, 2223 BAR claimed in total, active, logs rounds 1-3
//     order #60: 2260 BAR to u59, 2260 BAR claimed in total, active, logs rounds 1-3
//     order #61: 2296 BAR to u60, 2296 BAR claimed in total, active, logs rounds 1-3
//     order #62: 2333 BAR to u61, 2333 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 151135 FOO, 30 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 63, maxCount 10
//     result  : examined 0, claimed 0, next cursor 0
//     escrow  : 151135 FOO, 30 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
//
// [SCENARIO] 3. Cap 7: round 2 in 9 pages; the cursor order cancels between pages
// [INFO] SetMaxClaimBatchSize 7
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 75068, amountOutMin 74252
//     round   : 2, sold 75068 FOO, swap out 74252 BAR, router fee 111 BAR, execution fee 371 BAR
//     orders  : receive 73881 BAR, next round at 1234568040
//     escrow  : 76067 FOO, 73911 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 100
//     result  : examined 7, claimed 7, next cursor 7
//     order #1: 98 BAR to u0, 197 BAR claimed in total, active, logs rounds 1-3
//     order #2: 134 BAR to u1, 269 BAR claimed in total, active, logs rounds 1-3
//     order #3: 171 BAR to u2, 343 BAR claimed in total, active, logs rounds 1-3
//     order #4: 207 BAR to u3, 415 BAR claimed in total, active, logs rounds 1-3
//     order #5: 244 BAR to u4, 489 BAR claimed in total, active, logs rounds 1-3
//     order #6: 280 BAR to u5, 562 BAR claimed in total, active, logs rounds 1-3
//     order #7: 316 BAR to u6, 634 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 76067 FOO, 72461 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #7 by u6
//     refund  : 322 FOO
//     paid    : 0 BAR to u6, 634 BAR claimed in total, completed
//     escrow  : 75745 FOO, 72461 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 7, maxCount 100
//     result  : examined 7, claimed 7, next cursor 14
//     order #8: 353 BAR to u7, 708 BAR claimed in total, active, logs rounds 1-3
//     order #9: 389 BAR to u8, 781 BAR claimed in total, active, logs rounds 1-3
//     order #10: 426 BAR to u9, 854 BAR claimed in total, active, logs rounds 1-3
//     order #11: 462 BAR to u10, 927 BAR claimed in total, active, logs rounds 1-3
//     order #12: 498 BAR to u11, 999 BAR claimed in total, active, logs rounds 1-3
//     order #13: 535 BAR to u12, 1073 BAR claimed in total, active, logs rounds 1-3
//     order #14: 571 BAR to u13, 1146 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 75745 FOO, 69227 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 14, maxCount 100
//     result  : examined 7, claimed 7, next cursor 21
//     order #15: 608 BAR to u14, 1219 BAR claimed in total, active, logs rounds 1-3
//     order #16: 644 BAR to u15, 1292 BAR claimed in total, active, logs rounds 1-3
//     order #17: 681 BAR to u16, 1366 BAR claimed in total, active, logs rounds 1-3
//     order #18: 717 BAR to u17, 1438 BAR claimed in total, active, logs rounds 1-3
//     order #19: 753 BAR to u18, 1511 BAR claimed in total, active, logs rounds 1-3
//     order #20: 790 BAR to u19, 1585 BAR claimed in total, active, logs rounds 1-3
//     order #21: 826 BAR to u20, 1657 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 75745 FOO, 64208 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 21, maxCount 100
//     result  : examined 7, claimed 7, next cursor 28
//     order #22: 863 BAR to u21, 1731 BAR claimed in total, active, logs rounds 1-3
//     order #23: 899 BAR to u22, 1803 BAR claimed in total, active, logs rounds 1-3
//     order #24: 935 BAR to u23, 1876 BAR claimed in total, active, logs rounds 1-3
//     order #25: 972 BAR to u24, 1950 BAR claimed in total, active, logs rounds 1-3
//     order #26: 1008 BAR to u25, 2022 BAR claimed in total, active, logs rounds 1-3
//     order #27: 1045 BAR to u26, 2096 BAR claimed in total, active, logs rounds 1-3
//     order #28: 1081 BAR to u27, 2169 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 75745 FOO, 57405 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 28, maxCount 100
//     result  : examined 7, claimed 7, next cursor 35
//     order #29: 1118 BAR to u28, 2242 BAR claimed in total, active, logs rounds 1-3
//     order #30: 1154 BAR to u29, 2315 BAR claimed in total, active, logs rounds 1-3
//     order #31: 1190 BAR to u30, 2387 BAR claimed in total, active, logs rounds 1-3
//     order #32: 1227 BAR to u31, 2461 BAR claimed in total, active, logs rounds 1-3
//     order #33: 1263 BAR to u32, 2534 BAR claimed in total, active, logs rounds 1-3
//     order #34: 1300 BAR to u33, 2607 BAR claimed in total, active, logs rounds 1-3
//     order #35: 1336 BAR to u34, 2680 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 75745 FOO, 48817 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 35, maxCount 100
//     result  : examined 7, claimed 7, next cursor 42
//     order #36: 1372 BAR to u35, 2753 BAR claimed in total, active, logs rounds 1-3
//     order #37: 1409 BAR to u36, 2826 BAR claimed in total, active, logs rounds 1-3
//     order #38: 1445 BAR to u37, 2899 BAR claimed in total, active, logs rounds 1-3
//     order #39: 1482 BAR to u38, 2973 BAR claimed in total, active, logs rounds 1-3
//     order #40: 1518 BAR to u39, 3045 BAR claimed in total, active, logs rounds 1-3
//     order #41: 1555 BAR to u40, 3119 BAR claimed in total, active, logs rounds 1-3
//     order #42: 1591 BAR to u41, 3191 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 75745 FOO, 38445 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 42, maxCount 100
//     result  : examined 7, claimed 7, next cursor 49
//     order #43: 1627 BAR to u42, 3264 BAR claimed in total, active, logs rounds 1-3
//     order #44: 1664 BAR to u43, 3338 BAR claimed in total, active, logs rounds 1-3
//     order #45: 1700 BAR to u44, 3410 BAR claimed in total, active, logs rounds 1-3
//     order #46: 1737 BAR to u45, 3484 BAR claimed in total, active, logs rounds 1-3
//     order #47: 1773 BAR to u46, 3557 BAR claimed in total, active, logs rounds 1-3
//     order #48: 1809 BAR to u47, 3629 BAR claimed in total, active, logs rounds 1-3
//     order #49: 1846 BAR to u48, 3703 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 75745 FOO, 26289 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 49, maxCount 100
//     result  : examined 7, claimed 7, next cursor 57
//     order #50: 1882 BAR to u49, 3775 BAR claimed in total, active, logs rounds 1-3
//     order #51: 1919 BAR to u50, 3849 BAR claimed in total, active, logs rounds 1-3
//     order #52: 1955 BAR to u51, 3922 BAR claimed in total, active, logs rounds 1-3
//     order #53: 1991 BAR to u52, 3994 BAR claimed in total, active, logs rounds 1-3
//     order #54: 2028 BAR to u53, 4068 BAR claimed in total, active, logs rounds 1-3
//     order #56: 2101 BAR to u55, 4214 BAR claimed in total, active, logs rounds 1-3
//     order #57: 2137 BAR to u56, 4287 BAR claimed in total, active, logs rounds 1-3
//     escrow  : 75745 FOO, 12276 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 57, maxCount 100
//     result  : examined 6, claimed 6, next cursor 0
//     order #58: 2174 BAR to u57, 4361 BAR claimed in total, active, logs rounds 1-3
//     order #59: 2210 BAR to u58, 4433 BAR claimed in total, active, logs rounds 1-3
//     order #60: 2246 BAR to u59, 4506 BAR claimed in total, active, logs rounds 1-3
//     order #61: 2283 BAR to u60, 4579 BAR claimed in total, active, logs rounds 1-3
//     order #62: 2319 BAR to u61, 4652 BAR claimed in total, active, logs rounds 1-3
//     order #63: 983 BAR to late, 983 BAR claimed in total, active, logs rounds 2-4
//     escrow  : 75745 FOO, 61 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2 claimed in 9 pages
//
// [SCENARIO] 4. maxOrderCount 5 below the cap: round 3 in 13 pages, originals complete
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 74746, amountOutMin 73502
//     round   : 3, sold 74746 FOO, swap out 73502 BAR, router fee 110 BAR, execution fee 367 BAR
//     orders  : receive 73135 BAR, next round at 1234568100
//     escrow  : 999 FOO, 73196 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 5
//     result  : examined 5, claimed 5, next cursor 5
//     order #1: 97 BAR to u0, 294 BAR claimed in total, completed
//     order #2: 134 BAR to u1, 403 BAR claimed in total, completed
//     order #3: 170 BAR to u2, 513 BAR claimed in total, completed
//     order #4: 206 BAR to u3, 621 BAR claimed in total, completed
//     order #5: 242 BAR to u4, 731 BAR claimed in total, completed
//     escrow  : 999 FOO, 72347 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 5, maxCount 5
//     result  : examined 5, claimed 5, next cursor 11
//     order #6: 278 BAR to u5, 840 BAR claimed in total, completed
//     order #8: 351 BAR to u7, 1059 BAR claimed in total, completed
//     order #9: 387 BAR to u8, 1168 BAR claimed in total, completed
//     order #10: 423 BAR to u9, 1277 BAR claimed in total, completed
//     order #11: 459 BAR to u10, 1386 BAR claimed in total, completed
//     escrow  : 999 FOO, 70449 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 11, maxCount 5
//     result  : examined 5, claimed 5, next cursor 16
//     order #12: 496 BAR to u11, 1495 BAR claimed in total, completed
//     order #13: 532 BAR to u12, 1605 BAR claimed in total, completed
//     order #14: 568 BAR to u13, 1714 BAR claimed in total, completed
//     order #15: 604 BAR to u14, 1823 BAR claimed in total, completed
//     order #16: 640 BAR to u15, 1932 BAR claimed in total, completed
//     escrow  : 999 FOO, 67609 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 16, maxCount 5
//     result  : examined 5, claimed 5, next cursor 21
//     order #17: 677 BAR to u16, 2043 BAR claimed in total, completed
//     order #18: 713 BAR to u17, 2151 BAR claimed in total, completed
//     order #19: 749 BAR to u18, 2260 BAR claimed in total, completed
//     order #20: 785 BAR to u19, 2370 BAR claimed in total, completed
//     order #21: 821 BAR to u20, 2478 BAR claimed in total, completed
//     escrow  : 999 FOO, 63864 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 21, maxCount 5
//     result  : examined 5, claimed 5, next cursor 26
//     order #22: 858 BAR to u21, 2589 BAR claimed in total, completed
//     order #23: 894 BAR to u22, 2697 BAR claimed in total, completed
//     order #24: 930 BAR to u23, 2806 BAR claimed in total, completed
//     order #25: 966 BAR to u24, 2916 BAR claimed in total, completed
//     order #26: 1002 BAR to u25, 3024 BAR claimed in total, completed
//     escrow  : 999 FOO, 59214 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 26, maxCount 5
//     result  : examined 5, claimed 5, next cursor 31
//     order #27: 1039 BAR to u26, 3135 BAR claimed in total, completed
//     order #28: 1075 BAR to u27, 3244 BAR claimed in total, completed
//     order #29: 1111 BAR to u28, 3353 BAR claimed in total, completed
//     order #30: 1147 BAR to u29, 3462 BAR claimed in total, completed
//     order #31: 1183 BAR to u30, 3570 BAR claimed in total, completed
//     escrow  : 999 FOO, 53659 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 31, maxCount 5
//     result  : examined 5, claimed 5, next cursor 36
//     order #32: 1220 BAR to u31, 3681 BAR claimed in total, completed
//     order #33: 1256 BAR to u32, 3790 BAR claimed in total, completed
//     order #34: 1292 BAR to u33, 3899 BAR claimed in total, completed
//     order #35: 1328 BAR to u34, 4008 BAR claimed in total, completed
//     order #36: 1364 BAR to u35, 4117 BAR claimed in total, completed
//     escrow  : 999 FOO, 47199 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 36, maxCount 5
//     result  : examined 5, claimed 5, next cursor 41
//     order #37: 1401 BAR to u36, 4227 BAR claimed in total, completed
//     order #38: 1437 BAR to u37, 4336 BAR claimed in total, completed
//     order #39: 1473 BAR to u38, 4446 BAR claimed in total, completed
//     order #40: 1509 BAR to u39, 4554 BAR claimed in total, completed
//     order #41: 1545 BAR to u40, 4664 BAR claimed in total, completed
//     escrow  : 999 FOO, 39834 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 41, maxCount 5
//     result  : examined 5, claimed 5, next cursor 46
//     order #42: 1582 BAR to u41, 4773 BAR claimed in total, completed
//     order #43: 1618 BAR to u42, 4882 BAR claimed in total, completed
//     order #44: 1654 BAR to u43, 4992 BAR claimed in total, completed
//     order #45: 1690 BAR to u44, 5100 BAR claimed in total, completed
//     order #46: 1726 BAR to u45, 5210 BAR claimed in total, completed
//     escrow  : 999 FOO, 31564 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 46, maxCount 5
//     result  : examined 5, claimed 5, next cursor 51
//     order #47: 1763 BAR to u46, 5320 BAR claimed in total, completed
//     order #48: 1799 BAR to u47, 5428 BAR claimed in total, completed
//     order #49: 1835 BAR to u48, 5538 BAR claimed in total, completed
//     order #50: 1871 BAR to u49, 5646 BAR claimed in total, completed
//     order #51: 1907 BAR to u50, 5756 BAR claimed in total, completed
//     escrow  : 999 FOO, 22389 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 51, maxCount 5
//     result  : examined 5, claimed 5, next cursor 57
//     order #52: 1944 BAR to u51, 5866 BAR claimed in total, completed
//     order #53: 1980 BAR to u52, 5974 BAR claimed in total, completed
//     order #54: 2016 BAR to u53, 6084 BAR claimed in total, completed
//     order #56: 2088 BAR to u55, 6302 BAR claimed in total, completed
//     order #57: 2125 BAR to u56, 6412 BAR claimed in total, completed
//     escrow  : 999 FOO, 12236 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 57, maxCount 5
//     result  : examined 5, claimed 5, next cursor 62
//     order #58: 2161 BAR to u57, 6522 BAR claimed in total, completed
//     order #59: 2197 BAR to u58, 6630 BAR claimed in total, completed
//     order #60: 2233 BAR to u59, 6739 BAR claimed in total, completed
//     order #61: 2269 BAR to u60, 6848 BAR claimed in total, completed
//     order #62: 2306 BAR to u61, 6958 BAR claimed in total, completed
//     escrow  : 999 FOO, 1070 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 62, maxCount 5
//     result  : examined 1, claimed 1, next cursor 0
//     order #63: 977 BAR to late, 1960 BAR claimed in total, active, logs rounds 2-4
//     escrow  : 999 FOO, 93 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3 claimed in 13 pages
// [INFO] GetOrderIDsByGroup FOO>BAR:60:0
//     result  : orders [63] (only the late order is left)
//
// [SCENARIO] 5. The late order finishes; one page completes it
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 999, amountOutMin 979
//     round   : 4, sold 999 FOO, swap out 979 BAR, router fee 1 BAR, execution fee 4 BAR
//     orders  : receive 975 BAR, next round at 1234568160
//     escrow  : 0 FOO, 1068 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 5
//     result  : examined 1, claimed 1, next cursor 0
//     order #63: 974 BAR to late, 2934 BAR claimed in total, completed
//     escrow  : 0 FOO, 94 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: 63 orders received 223400 BAR, owners were paid 223306 BAR, 94 BAR dust stays in escrow
//
// [SCENARIO] done
