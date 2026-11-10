// PKGPATH: gno.land/r/demo/main

// DCA order - ClaimGroupOrders pagination with more orders than the batch
// cap (default maxClaimBatchSize 50, then 7). Pages follow the cursor in ID
// order; orders joining or cancelling between pages, including the order
// the cursor points at, are neither skipped nor paid twice; the last page
// returns cursor 0; every owner receives exactly its accrued output, net of
// its 50 bps execution fee, which rounds forward to protocol_fee.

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

	// Rounds forwarded the fees earlier payouts charged; the last payout's
	// fee stays pending beside the rounding dust.
	pending := h.PendingExecutionFee(h.BarPath)
	h.Eq(h.TotalCharged(h.BarPath)-h.TotalForwarded(h.BarPath), pending)
	h.Ok(pending > 0, "the last payout must leave its execution fee pending")
	dust := h.Escrow(h.BarPath) - pending
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath)-h.TotalCharged(h.BarPath), dust)
	h.Ok(dust >= 0, "the escrow must cover every payout")
	h.Info(ufmt.Sprintf("Total: %d orders received %d BAR, owners were paid %d BAR, execution fees %d BAR (%d forwarded, %d pending), %d BAR dust stays in escrow",
		orderCount+1, g.TotalOut, h.TotalPaid(h.BarPath), h.TotalCharged(h.BarPath), h.TotalForwarded(h.BarPath), pending, dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 50 bps
//
// [SCENARIO] 1. 62 orders join one group
// [INFO] CreateOrder by u0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 300 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 300 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 137 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 411 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 711 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 174 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #3 in FOO>BAR:60:0, rounds 1-3, deposit 522 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 1233 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 211 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #4 in FOO>BAR:60:0, rounds 1-3, deposit 633 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 1866 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 248 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #5 in FOO>BAR:60:0, rounds 1-3, deposit 744 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 2610 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 285 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #6 in FOO>BAR:60:0, rounds 1-3, deposit 855 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3465 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u6
//     input   : FOO -> BAR, interval 60s, slot offset 0, 322 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #7 in FOO>BAR:60:0, rounds 1-3, deposit 966 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 4431 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u7
//     input   : FOO -> BAR, interval 60s, slot offset 0, 359 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #8 in FOO>BAR:60:0, rounds 1-3, deposit 1077 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 5508 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u8
//     input   : FOO -> BAR, interval 60s, slot offset 0, 396 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #9 in FOO>BAR:60:0, rounds 1-3, deposit 1188 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 6696 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u9
//     input   : FOO -> BAR, interval 60s, slot offset 0, 433 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #10 in FOO>BAR:60:0, rounds 1-3, deposit 1299 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 7995 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u10
//     input   : FOO -> BAR, interval 60s, slot offset 0, 470 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #11 in FOO>BAR:60:0, rounds 1-3, deposit 1410 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 9405 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u11
//     input   : FOO -> BAR, interval 60s, slot offset 0, 507 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #12 in FOO>BAR:60:0, rounds 1-3, deposit 1521 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 10926 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u12
//     input   : FOO -> BAR, interval 60s, slot offset 0, 544 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #13 in FOO>BAR:60:0, rounds 1-3, deposit 1632 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 12558 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u13
//     input   : FOO -> BAR, interval 60s, slot offset 0, 581 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #14 in FOO>BAR:60:0, rounds 1-3, deposit 1743 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 14301 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u14
//     input   : FOO -> BAR, interval 60s, slot offset 0, 618 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #15 in FOO>BAR:60:0, rounds 1-3, deposit 1854 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 16155 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u15
//     input   : FOO -> BAR, interval 60s, slot offset 0, 655 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #16 in FOO>BAR:60:0, rounds 1-3, deposit 1965 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 18120 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u16
//     input   : FOO -> BAR, interval 60s, slot offset 0, 692 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #17 in FOO>BAR:60:0, rounds 1-3, deposit 2076 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 20196 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u17
//     input   : FOO -> BAR, interval 60s, slot offset 0, 729 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #18 in FOO>BAR:60:0, rounds 1-3, deposit 2187 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 22383 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u18
//     input   : FOO -> BAR, interval 60s, slot offset 0, 766 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #19 in FOO>BAR:60:0, rounds 1-3, deposit 2298 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 24681 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u19
//     input   : FOO -> BAR, interval 60s, slot offset 0, 803 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #20 in FOO>BAR:60:0, rounds 1-3, deposit 2409 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 27090 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u20
//     input   : FOO -> BAR, interval 60s, slot offset 0, 840 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #21 in FOO>BAR:60:0, rounds 1-3, deposit 2520 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 29610 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u21
//     input   : FOO -> BAR, interval 60s, slot offset 0, 877 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #22 in FOO>BAR:60:0, rounds 1-3, deposit 2631 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 32241 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u22
//     input   : FOO -> BAR, interval 60s, slot offset 0, 914 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #23 in FOO>BAR:60:0, rounds 1-3, deposit 2742 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 34983 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u23
//     input   : FOO -> BAR, interval 60s, slot offset 0, 951 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #24 in FOO>BAR:60:0, rounds 1-3, deposit 2853 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 37836 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u24
//     input   : FOO -> BAR, interval 60s, slot offset 0, 988 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #25 in FOO>BAR:60:0, rounds 1-3, deposit 2964 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 40800 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u25
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1025 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #26 in FOO>BAR:60:0, rounds 1-3, deposit 3075 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 43875 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u26
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1062 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #27 in FOO>BAR:60:0, rounds 1-3, deposit 3186 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 47061 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u27
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1099 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #28 in FOO>BAR:60:0, rounds 1-3, deposit 3297 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 50358 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u28
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1136 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #29 in FOO>BAR:60:0, rounds 1-3, deposit 3408 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 53766 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u29
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1173 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #30 in FOO>BAR:60:0, rounds 1-3, deposit 3519 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 57285 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u30
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1210 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #31 in FOO>BAR:60:0, rounds 1-3, deposit 3630 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 60915 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u31
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1247 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #32 in FOO>BAR:60:0, rounds 1-3, deposit 3741 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 64656 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u32
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1284 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #33 in FOO>BAR:60:0, rounds 1-3, deposit 3852 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 68508 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u33
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1321 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #34 in FOO>BAR:60:0, rounds 1-3, deposit 3963 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 72471 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u34
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1358 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #35 in FOO>BAR:60:0, rounds 1-3, deposit 4074 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 76545 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u35
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1395 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #36 in FOO>BAR:60:0, rounds 1-3, deposit 4185 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 80730 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u36
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1432 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #37 in FOO>BAR:60:0, rounds 1-3, deposit 4296 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 85026 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u37
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1469 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #38 in FOO>BAR:60:0, rounds 1-3, deposit 4407 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 89433 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u38
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1506 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #39 in FOO>BAR:60:0, rounds 1-3, deposit 4518 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 93951 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u39
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1543 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #40 in FOO>BAR:60:0, rounds 1-3, deposit 4629 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 98580 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u40
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1580 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #41 in FOO>BAR:60:0, rounds 1-3, deposit 4740 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 103320 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u41
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1617 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #42 in FOO>BAR:60:0, rounds 1-3, deposit 4851 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 108171 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u42
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1654 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #43 in FOO>BAR:60:0, rounds 1-3, deposit 4962 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 113133 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u43
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1691 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #44 in FOO>BAR:60:0, rounds 1-3, deposit 5073 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 118206 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u44
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1728 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #45 in FOO>BAR:60:0, rounds 1-3, deposit 5184 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 123390 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u45
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1765 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #46 in FOO>BAR:60:0, rounds 1-3, deposit 5295 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 128685 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u46
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1802 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #47 in FOO>BAR:60:0, rounds 1-3, deposit 5406 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 134091 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u47
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1839 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #48 in FOO>BAR:60:0, rounds 1-3, deposit 5517 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 139608 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u48
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1876 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #49 in FOO>BAR:60:0, rounds 1-3, deposit 5628 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 145236 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u49
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1913 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #50 in FOO>BAR:60:0, rounds 1-3, deposit 5739 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 150975 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u50
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1950 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #51 in FOO>BAR:60:0, rounds 1-3, deposit 5850 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 156825 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u51
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1987 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #52 in FOO>BAR:60:0, rounds 1-3, deposit 5961 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 162786 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u52
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2024 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #53 in FOO>BAR:60:0, rounds 1-3, deposit 6072 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 168858 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u53
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2061 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #54 in FOO>BAR:60:0, rounds 1-3, deposit 6183 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 175041 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u54
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2098 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #55 in FOO>BAR:60:0, rounds 1-3, deposit 6294 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 181335 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u55
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2135 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #56 in FOO>BAR:60:0, rounds 1-3, deposit 6405 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 187740 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u56
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2172 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #57 in FOO>BAR:60:0, rounds 1-3, deposit 6516 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 194256 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u57
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2209 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #58 in FOO>BAR:60:0, rounds 1-3, deposit 6627 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 200883 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u58
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2246 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #59 in FOO>BAR:60:0, rounds 1-3, deposit 6738 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 207621 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u59
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2283 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #60 in FOO>BAR:60:0, rounds 1-3, deposit 6849 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 214470 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u60
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2320 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #61 in FOO>BAR:60:0, rounds 1-3, deposit 6960 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 221430 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by u61
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2357 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #62 in FOO>BAR:60:0, rounds 1-3, deposit 7071 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 228501 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Group FOO>BAR:60:0 has 62 active orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 76167, amountOutMin 75900
//     round   : 1, sold 76167 FOO, swap out 75900 BAR, max order fee rate 50 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 75900 BAR before their execution fees, next round at 1234567980
//     escrow  : 152334 FOO, 75900 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Default cap 50: maxOrderCount 100 is capped, the cursor continues
// [INFO] Max claim batch size is 50
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 100
//     result  : examined 50, claimed 50, next cursor 50
//     order #1: 99 BAR to u0, 99 BAR claimed in total, execution fee 0 BAR at 50 bps, active, logs rounds 1-3
//     order #2: 136 BAR to u1, 136 BAR claimed in total, execution fee 0 BAR at 50 bps, active, logs rounds 1-3
//     order #3: 173 BAR to u2, 173 BAR claimed in total, execution fee 0 BAR at 50 bps, active, logs rounds 1-3
//     order #4: 209 BAR to u3, 209 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #5: 246 BAR to u4, 246 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #6: 283 BAR to u5, 283 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #7: 319 BAR to u6, 319 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #8: 356 BAR to u7, 356 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #9: 393 BAR to u8, 393 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #10: 429 BAR to u9, 429 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #11: 466 BAR to u10, 466 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #12: 503 BAR to u11, 503 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #13: 540 BAR to u12, 540 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #14: 576 BAR to u13, 576 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #15: 612 BAR to u14, 612 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     order #16: 649 BAR to u15, 649 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     order #17: 686 BAR to u16, 686 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     order #18: 723 BAR to u17, 723 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     order #19: 760 BAR to u18, 760 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     order #20: 796 BAR to u19, 796 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #21: 833 BAR to u20, 833 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #22: 869 BAR to u21, 869 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #23: 906 BAR to u22, 906 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #24: 943 BAR to u23, 943 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #25: 980 BAR to u24, 980 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #26: 1016 BAR to u25, 1016 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     order #27: 1053 BAR to u26, 1053 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     order #28: 1090 BAR to u27, 1090 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     order #29: 1127 BAR to u28, 1127 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     order #30: 1163 BAR to u29, 1163 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     order #31: 1199 BAR to u30, 1199 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #32: 1236 BAR to u31, 1236 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #33: 1273 BAR to u32, 1273 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #34: 1310 BAR to u33, 1310 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #35: 1347 BAR to u34, 1347 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #36: 1384 BAR to u35, 1384 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #37: 1419 BAR to u36, 1419 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #38: 1456 BAR to u37, 1456 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #39: 1493 BAR to u38, 1493 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #40: 1530 BAR to u39, 1530 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #41: 1567 BAR to u40, 1567 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #42: 1603 BAR to u41, 1603 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     order #43: 1640 BAR to u42, 1640 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     order #44: 1677 BAR to u43, 1677 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     order #45: 1713 BAR to u44, 1713 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     order #46: 1750 BAR to u45, 1750 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     order #47: 1787 BAR to u46, 1787 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     order #48: 1823 BAR to u47, 1823 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     order #49: 1860 BAR to u48, 1860 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     order #50: 1897 BAR to u49, 1897 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 152334 FOO, 26002 BAR, pending execution fee 0 FOO / 226 BAR
// [INFO] CreateOrder by late
//     input   : FOO -> BAR, interval 60s, slot offset 0, 999 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #63 in FOO>BAR:60:0, rounds 2-4, deposit 2997 FOO, next round at 1234567980
//     logs    : rounds 2-4
//     escrow  : 155331 FOO, 26002 BAR, pending execution fee 0 FOO / 226 BAR
// [INFO] CancelOrder order #55 by u54
//     refund  : 4196 FOO
//     paid    : 2080 BAR to u54, 2080 BAR claimed in total, execution fee 10 BAR at 50 bps, completed
//     escrow  : 151135 FOO, 23922 BAR, pending execution fee 0 FOO / 236 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 50, maxCount 100
//     result  : examined 12, claimed 11, next cursor 0
//     order #51: 1934 BAR to u50, 1934 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     order #52: 1971 BAR to u51, 1971 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     order #53: 2006 BAR to u52, 2006 BAR claimed in total, execution fee 10 BAR at 50 bps, active, logs rounds 1-3
//     order #54: 2043 BAR to u53, 2043 BAR claimed in total, execution fee 10 BAR at 50 bps, active, logs rounds 1-3
//     order #56: 2117 BAR to u55, 2117 BAR claimed in total, execution fee 10 BAR at 50 bps, active, logs rounds 1-3
//     order #57: 2154 BAR to u56, 2154 BAR claimed in total, execution fee 10 BAR at 50 bps, active, logs rounds 1-3
//     order #58: 2190 BAR to u57, 2190 BAR claimed in total, execution fee 11 BAR at 50 bps, active, logs rounds 1-3
//     order #59: 2227 BAR to u58, 2227 BAR claimed in total, execution fee 11 BAR at 50 bps, active, logs rounds 1-3
//     order #60: 2263 BAR to u59, 2263 BAR claimed in total, execution fee 11 BAR at 50 bps, active, logs rounds 1-3
//     order #61: 2300 BAR to u60, 2300 BAR claimed in total, execution fee 11 BAR at 50 bps, active, logs rounds 1-3
//     order #62: 2337 BAR to u61, 2337 BAR claimed in total, execution fee 11 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 151135 FOO, 380 BAR, pending execution fee 0 FOO / 349 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 63, maxCount 10
//     result  : examined 0, claimed 0, next cursor 0
//     escrow  : 151135 FOO, 380 BAR, pending execution fee 0 FOO / 349 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
//
// [SCENARIO] 3. Cap 7: round 2 in 9 pages; the cursor order cancels between pages
// [INFO] SetMaxClaimBatchSize 7
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 75068, amountOutMin 74363
//     round   : 2, sold 75068 FOO, swap out 74363 BAR, max order fee rate 50 bps, pending execution fee forwarded 349 BAR
//     orders  : receive 74363 BAR before their execution fees, next round at 1234568040
//     escrow  : 76067 FOO, 74394 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 100
//     result  : examined 7, claimed 7, next cursor 7
//     order #1: 99 BAR to u0, 198 BAR claimed in total, execution fee 0 BAR at 50 bps, active, logs rounds 1-3
//     order #2: 134 BAR to u1, 270 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #3: 171 BAR to u2, 344 BAR claimed in total, execution fee 1 BAR at 50 bps, active, logs rounds 1-3
//     order #4: 208 BAR to u3, 417 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #5: 244 BAR to u4, 490 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #6: 281 BAR to u5, 564 BAR claimed in total, execution fee 2 BAR at 50 bps, active, logs rounds 1-3
//     order #7: 316 BAR to u6, 635 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 76067 FOO, 72941 BAR, pending execution fee 0 FOO / 7 BAR
// [INFO] CancelOrder order #7 by u6
//     refund  : 322 FOO
//     paid    : 0 BAR to u6, 635 BAR claimed in total, execution fee 3 BAR at 50 bps, completed
//     escrow  : 75745 FOO, 72941 BAR, pending execution fee 0 FOO / 7 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 7, maxCount 100
//     result  : examined 7, claimed 7, next cursor 14
//     order #8: 353 BAR to u7, 709 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     order #9: 390 BAR to u8, 783 BAR claimed in total, execution fee 3 BAR at 50 bps, active, logs rounds 1-3
//     order #10: 426 BAR to u9, 855 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #11: 463 BAR to u10, 929 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 1-3
//     order #12: 499 BAR to u11, 1002 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     order #13: 535 BAR to u12, 1075 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     order #14: 572 BAR to u13, 1148 BAR claimed in total, execution fee 5 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 75745 FOO, 69703 BAR, pending execution fee 0 FOO / 24 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 14, maxCount 100
//     result  : examined 7, claimed 7, next cursor 21
//     order #15: 609 BAR to u14, 1221 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #16: 645 BAR to u15, 1294 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #17: 682 BAR to u16, 1368 BAR claimed in total, execution fee 6 BAR at 50 bps, active, logs rounds 1-3
//     order #18: 718 BAR to u17, 1441 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #19: 754 BAR to u18, 1514 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #20: 792 BAR to u19, 1588 BAR claimed in total, execution fee 7 BAR at 50 bps, active, logs rounds 1-3
//     order #21: 828 BAR to u20, 1661 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 75745 FOO, 64675 BAR, pending execution fee 0 FOO / 48 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 21, maxCount 100
//     result  : examined 7, claimed 7, next cursor 28
//     order #22: 864 BAR to u21, 1733 BAR claimed in total, execution fee 8 BAR at 50 bps, active, logs rounds 1-3
//     order #23: 900 BAR to u22, 1806 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     order #24: 937 BAR to u23, 1880 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     order #25: 973 BAR to u24, 1953 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 1-3
//     order #26: 1010 BAR to u25, 2026 BAR claimed in total, execution fee 10 BAR at 50 bps, active, logs rounds 1-3
//     order #27: 1047 BAR to u26, 2100 BAR claimed in total, execution fee 10 BAR at 50 bps, active, logs rounds 1-3
//     order #28: 1083 BAR to u27, 2173 BAR claimed in total, execution fee 10 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 75745 FOO, 57861 BAR, pending execution fee 0 FOO / 82 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 28, maxCount 100
//     result  : examined 7, claimed 7, next cursor 35
//     order #29: 1119 BAR to u28, 2246 BAR claimed in total, execution fee 11 BAR at 50 bps, active, logs rounds 1-3
//     order #30: 1155 BAR to u29, 2318 BAR claimed in total, execution fee 11 BAR at 50 bps, active, logs rounds 1-3
//     order #31: 1192 BAR to u30, 2391 BAR claimed in total, execution fee 12 BAR at 50 bps, active, logs rounds 1-3
//     order #32: 1229 BAR to u31, 2465 BAR claimed in total, execution fee 12 BAR at 50 bps, active, logs rounds 1-3
//     order #33: 1265 BAR to u32, 2538 BAR claimed in total, execution fee 12 BAR at 50 bps, active, logs rounds 1-3
//     order #34: 1301 BAR to u33, 2611 BAR claimed in total, execution fee 13 BAR at 50 bps, active, logs rounds 1-3
//     order #35: 1338 BAR to u34, 2685 BAR claimed in total, execution fee 13 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 75745 FOO, 49262 BAR, pending execution fee 0 FOO / 126 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 35, maxCount 100
//     result  : examined 7, claimed 7, next cursor 42
//     order #36: 1374 BAR to u35, 2758 BAR claimed in total, execution fee 13 BAR at 50 bps, active, logs rounds 1-3
//     order #37: 1411 BAR to u36, 2830 BAR claimed in total, execution fee 14 BAR at 50 bps, active, logs rounds 1-3
//     order #38: 1448 BAR to u37, 2904 BAR claimed in total, execution fee 14 BAR at 50 bps, active, logs rounds 1-3
//     order #39: 1484 BAR to u38, 2977 BAR claimed in total, execution fee 14 BAR at 50 bps, active, logs rounds 1-3
//     order #40: 1520 BAR to u39, 3050 BAR claimed in total, execution fee 15 BAR at 50 bps, active, logs rounds 1-3
//     order #41: 1557 BAR to u40, 3124 BAR claimed in total, execution fee 15 BAR at 50 bps, active, logs rounds 1-3
//     order #42: 1593 BAR to u41, 3196 BAR claimed in total, execution fee 16 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 75745 FOO, 38875 BAR, pending execution fee 0 FOO / 178 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 42, maxCount 100
//     result  : examined 7, claimed 7, next cursor 49
//     order #43: 1630 BAR to u42, 3270 BAR claimed in total, execution fee 16 BAR at 50 bps, active, logs rounds 1-3
//     order #44: 1667 BAR to u43, 3344 BAR claimed in total, execution fee 16 BAR at 50 bps, active, logs rounds 1-3
//     order #45: 1702 BAR to u44, 3415 BAR claimed in total, execution fee 17 BAR at 50 bps, active, logs rounds 1-3
//     order #46: 1739 BAR to u45, 3489 BAR claimed in total, execution fee 17 BAR at 50 bps, active, logs rounds 1-3
//     order #47: 1776 BAR to u46, 3563 BAR claimed in total, execution fee 17 BAR at 50 bps, active, logs rounds 1-3
//     order #48: 1812 BAR to u47, 3635 BAR claimed in total, execution fee 18 BAR at 50 bps, active, logs rounds 1-3
//     order #49: 1849 BAR to u48, 3709 BAR claimed in total, execution fee 18 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 75745 FOO, 26700 BAR, pending execution fee 0 FOO / 239 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 49, maxCount 100
//     result  : examined 7, claimed 7, next cursor 57
//     order #50: 1885 BAR to u49, 3782 BAR claimed in total, execution fee 19 BAR at 50 bps, active, logs rounds 1-3
//     order #51: 1921 BAR to u50, 3855 BAR claimed in total, execution fee 19 BAR at 50 bps, active, logs rounds 1-3
//     order #52: 1958 BAR to u51, 3929 BAR claimed in total, execution fee 19 BAR at 50 bps, active, logs rounds 1-3
//     order #53: 1994 BAR to u52, 4000 BAR claimed in total, execution fee 20 BAR at 50 bps, active, logs rounds 1-3
//     order #54: 2031 BAR to u53, 4074 BAR claimed in total, execution fee 20 BAR at 50 bps, active, logs rounds 1-3
//     order #56: 2103 BAR to u55, 4220 BAR claimed in total, execution fee 21 BAR at 50 bps, active, logs rounds 1-3
//     order #57: 2140 BAR to u56, 4294 BAR claimed in total, execution fee 21 BAR at 50 bps, active, logs rounds 1-3
//     escrow  : 75745 FOO, 12668 BAR, pending execution fee 0 FOO / 311 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 57, maxCount 100
//     result  : examined 6, claimed 6, next cursor 0
//     order #58: 2178 BAR to u57, 4368 BAR claimed in total, execution fee 21 BAR at 50 bps, active, logs rounds 1-3
//     order #59: 2213 BAR to u58, 4440 BAR claimed in total, execution fee 22 BAR at 50 bps, active, logs rounds 1-3
//     order #60: 2250 BAR to u59, 4513 BAR claimed in total, execution fee 22 BAR at 50 bps, active, logs rounds 1-3
//     order #61: 2286 BAR to u60, 4586 BAR claimed in total, execution fee 23 BAR at 50 bps, active, logs rounds 1-3
//     order #62: 2322 BAR to u61, 4659 BAR claimed in total, execution fee 23 BAR at 50 bps, active, logs rounds 1-3
//     order #63: 985 BAR to late, 985 BAR claimed in total, execution fee 4 BAR at 50 bps, active, logs rounds 2-4
//     escrow  : 75745 FOO, 434 BAR, pending execution fee 0 FOO / 371 BAR
// [INFO] Round 2 claimed in 9 pages
//
// [SCENARIO] 4. maxOrderCount 5 below the cap: round 3 in 13 pages, originals complete
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 74746, amountOutMin 73612
//     round   : 3, sold 74746 FOO, swap out 73612 BAR, max order fee rate 50 bps, pending execution fee forwarded 371 BAR
//     orders  : receive 73612 BAR before their execution fees, next round at 1234568100
//     escrow  : 999 FOO, 73675 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 5
//     result  : examined 5, claimed 5, next cursor 5
//     order #1: 97 BAR to u0, 295 BAR claimed in total, execution fee 1 BAR at 50 bps, completed
//     order #2: 133 BAR to u1, 403 BAR claimed in total, execution fee 2 BAR at 50 bps, completed
//     order #3: 170 BAR to u2, 514 BAR claimed in total, execution fee 2 BAR at 50 bps, completed
//     order #4: 206 BAR to u3, 623 BAR claimed in total, execution fee 3 BAR at 50 bps, completed
//     order #5: 243 BAR to u4, 733 BAR claimed in total, execution fee 3 BAR at 50 bps, completed
//     escrow  : 999 FOO, 72826 BAR, pending execution fee 0 FOO / 5 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 5, maxCount 5
//     result  : examined 5, claimed 5, next cursor 11
//     order #6: 278 BAR to u5, 842 BAR claimed in total, execution fee 4 BAR at 50 bps, completed
//     order #8: 351 BAR to u7, 1060 BAR claimed in total, execution fee 5 BAR at 50 bps, completed
//     order #9: 387 BAR to u8, 1170 BAR claimed in total, execution fee 5 BAR at 50 bps, completed
//     order #10: 424 BAR to u9, 1279 BAR claimed in total, execution fee 6 BAR at 50 bps, completed
//     order #11: 460 BAR to u10, 1389 BAR claimed in total, execution fee 6 BAR at 50 bps, completed
//     escrow  : 999 FOO, 70926 BAR, pending execution fee 0 FOO / 15 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 11, maxCount 5
//     result  : examined 5, claimed 5, next cursor 16
//     order #12: 497 BAR to u11, 1499 BAR claimed in total, execution fee 7 BAR at 50 bps, completed
//     order #13: 532 BAR to u12, 1607 BAR claimed in total, execution fee 8 BAR at 50 bps, completed
//     order #14: 569 BAR to u13, 1717 BAR claimed in total, execution fee 8 BAR at 50 bps, completed
//     order #15: 605 BAR to u14, 1826 BAR claimed in total, execution fee 9 BAR at 50 bps, completed
//     order #16: 642 BAR to u15, 1936 BAR claimed in total, execution fee 9 BAR at 50 bps, completed
//     escrow  : 999 FOO, 68081 BAR, pending execution fee 0 FOO / 29 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 16, maxCount 5
//     result  : examined 5, claimed 5, next cursor 21
//     order #17: 677 BAR to u16, 2045 BAR claimed in total, execution fee 10 BAR at 50 bps, completed
//     order #18: 714 BAR to u17, 2155 BAR claimed in total, execution fee 10 BAR at 50 bps, completed
//     order #19: 750 BAR to u18, 2264 BAR claimed in total, execution fee 11 BAR at 50 bps, completed
//     order #20: 786 BAR to u19, 2374 BAR claimed in total, execution fee 11 BAR at 50 bps, completed
//     order #21: 823 BAR to u20, 2484 BAR claimed in total, execution fee 12 BAR at 50 bps, completed
//     escrow  : 999 FOO, 64331 BAR, pending execution fee 0 FOO / 48 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 21, maxCount 5
//     result  : examined 5, claimed 5, next cursor 26
//     order #22: 858 BAR to u21, 2591 BAR claimed in total, execution fee 13 BAR at 50 bps, completed
//     order #23: 896 BAR to u22, 2702 BAR claimed in total, execution fee 13 BAR at 50 bps, completed
//     order #24: 931 BAR to u23, 2811 BAR claimed in total, execution fee 14 BAR at 50 bps, completed
//     order #25: 968 BAR to u24, 2921 BAR claimed in total, execution fee 14 BAR at 50 bps, completed
//     order #26: 1004 BAR to u25, 3030 BAR claimed in total, execution fee 15 BAR at 50 bps, completed
//     escrow  : 999 FOO, 59674 BAR, pending execution fee 0 FOO / 72 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 26, maxCount 5
//     result  : examined 5, claimed 5, next cursor 31
//     order #27: 1040 BAR to u26, 3140 BAR claimed in total, execution fee 15 BAR at 50 bps, completed
//     order #28: 1076 BAR to u27, 3249 BAR claimed in total, execution fee 16 BAR at 50 bps, completed
//     order #29: 1113 BAR to u28, 3359 BAR claimed in total, execution fee 16 BAR at 50 bps, completed
//     order #30: 1149 BAR to u29, 3467 BAR claimed in total, execution fee 17 BAR at 50 bps, completed
//     order #31: 1186 BAR to u30, 3577 BAR claimed in total, execution fee 17 BAR at 50 bps, completed
//     escrow  : 999 FOO, 54110 BAR, pending execution fee 0 FOO / 99 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 31, maxCount 5
//     result  : examined 5, claimed 5, next cursor 36
//     order #32: 1222 BAR to u31, 3687 BAR claimed in total, execution fee 18 BAR at 50 bps, completed
//     order #33: 1257 BAR to u32, 3795 BAR claimed in total, execution fee 19 BAR at 50 bps, completed
//     order #34: 1294 BAR to u33, 3905 BAR claimed in total, execution fee 19 BAR at 50 bps, completed
//     order #35: 1330 BAR to u34, 4015 BAR claimed in total, execution fee 20 BAR at 50 bps, completed
//     order #36: 1366 BAR to u35, 4124 BAR claimed in total, execution fee 20 BAR at 50 bps, completed
//     escrow  : 999 FOO, 47641 BAR, pending execution fee 0 FOO / 132 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 36, maxCount 5
//     result  : examined 5, claimed 5, next cursor 41
//     order #37: 1403 BAR to u36, 4233 BAR claimed in total, execution fee 21 BAR at 50 bps, completed
//     order #38: 1439 BAR to u37, 4343 BAR claimed in total, execution fee 21 BAR at 50 bps, completed
//     order #39: 1475 BAR to u38, 4452 BAR claimed in total, execution fee 22 BAR at 50 bps, completed
//     order #40: 1512 BAR to u39, 4562 BAR claimed in total, execution fee 22 BAR at 50 bps, completed
//     order #41: 1548 BAR to u40, 4672 BAR claimed in total, execution fee 23 BAR at 50 bps, completed
//     escrow  : 999 FOO, 40264 BAR, pending execution fee 0 FOO / 169 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 41, maxCount 5
//     result  : examined 5, claimed 5, next cursor 46
//     order #42: 1584 BAR to u41, 4780 BAR claimed in total, execution fee 24 BAR at 50 bps, completed
//     order #43: 1620 BAR to u42, 4890 BAR claimed in total, execution fee 24 BAR at 50 bps, completed
//     order #44: 1656 BAR to u43, 5000 BAR claimed in total, execution fee 25 BAR at 50 bps, completed
//     order #45: 1693 BAR to u44, 5108 BAR claimed in total, execution fee 25 BAR at 50 bps, completed
//     order #46: 1729 BAR to u45, 5218 BAR claimed in total, execution fee 26 BAR at 50 bps, completed
//     escrow  : 999 FOO, 31982 BAR, pending execution fee 0 FOO / 211 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 46, maxCount 5
//     result  : examined 5, claimed 5, next cursor 51
//     order #47: 1765 BAR to u46, 5328 BAR claimed in total, execution fee 26 BAR at 50 bps, completed
//     order #48: 1802 BAR to u47, 5437 BAR claimed in total, execution fee 27 BAR at 50 bps, completed
//     order #49: 1838 BAR to u48, 5547 BAR claimed in total, execution fee 27 BAR at 50 bps, completed
//     order #50: 1874 BAR to u49, 5656 BAR claimed in total, execution fee 28 BAR at 50 bps, completed
//     order #51: 1911 BAR to u50, 5766 BAR claimed in total, execution fee 28 BAR at 50 bps, completed
//     escrow  : 999 FOO, 22792 BAR, pending execution fee 0 FOO / 256 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 51, maxCount 5
//     result  : examined 5, claimed 5, next cursor 57
//     order #52: 1946 BAR to u51, 5875 BAR claimed in total, execution fee 29 BAR at 50 bps, completed
//     order #53: 1983 BAR to u52, 5983 BAR claimed in total, execution fee 30 BAR at 50 bps, completed
//     order #54: 2019 BAR to u53, 6093 BAR claimed in total, execution fee 30 BAR at 50 bps, completed
//     order #56: 2092 BAR to u55, 6312 BAR claimed in total, execution fee 31 BAR at 50 bps, completed
//     order #57: 2128 BAR to u56, 6422 BAR claimed in total, execution fee 32 BAR at 50 bps, completed
//     escrow  : 999 FOO, 12624 BAR, pending execution fee 0 FOO / 307 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 57, maxCount 5
//     result  : examined 5, claimed 5, next cursor 62
//     order #58: 2164 BAR to u57, 6532 BAR claimed in total, execution fee 32 BAR at 50 bps, completed
//     order #59: 2200 BAR to u58, 6640 BAR claimed in total, execution fee 33 BAR at 50 bps, completed
//     order #60: 2237 BAR to u59, 6750 BAR claimed in total, execution fee 33 BAR at 50 bps, completed
//     order #61: 2273 BAR to u60, 6859 BAR claimed in total, execution fee 34 BAR at 50 bps, completed
//     order #62: 2309 BAR to u61, 6968 BAR claimed in total, execution fee 35 BAR at 50 bps, completed
//     escrow  : 999 FOO, 1441 BAR, pending execution fee 0 FOO / 363 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 62, maxCount 5
//     result  : examined 1, claimed 1, next cursor 0
//     order #63: 978 BAR to late, 1963 BAR claimed in total, execution fee 9 BAR at 50 bps, active, logs rounds 2-4
//     escrow  : 999 FOO, 463 BAR, pending execution fee 0 FOO / 368 BAR
// [INFO] Round 3 claimed in 13 pages
// [INFO] GetOrderIDsByGroup FOO>BAR:60:0
//     result  : orders [63] (only the late order is left)
//
// [SCENARIO] 5. The late order finishes; one page completes it
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 999, amountOutMin 980
//     round   : 4, sold 999 FOO, swap out 980 BAR, max order fee rate 50 bps, pending execution fee forwarded 368 BAR
//     orders  : receive 980 BAR before their execution fees, next round at 1234568160
//     escrow  : 0 FOO, 1075 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 5
//     result  : examined 1, claimed 1, next cursor 0
//     order #63: 974 BAR to late, 2937 BAR claimed in total, execution fee 14 BAR at 50 bps, completed
//     escrow  : 0 FOO, 101 BAR, pending execution fee 0 FOO / 5 BAR
// [INFO] Total: 63 orders received 224855 BAR, owners were paid 223666 BAR, execution fees 1093 BAR (1088 forwarded, 5 pending), 96 BAR dust stays in escrow
//
// [SCENARIO] done
