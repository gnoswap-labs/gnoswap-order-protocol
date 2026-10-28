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
	h.SetExecutionFeeRate(0, cur, 50)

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
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=50
// [SCENARIO] 1. 62 orders join one group
// [INFO] create order=1 owner=u0 group=FOO>BAR:60:0 amountPerExecution=100 rounds=1-3 deposit=300 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=300 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=2 owner=u1 group=FOO>BAR:60:0 amountPerExecution=137 rounds=1-3 deposit=411 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=711 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=3 owner=u2 group=FOO>BAR:60:0 amountPerExecution=174 rounds=1-3 deposit=522 next=1234567920
// [INFO] log order=3 logs=[1-3]
// [INFO] escrow FOO=1233 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=4 owner=u3 group=FOO>BAR:60:0 amountPerExecution=211 rounds=1-3 deposit=633 next=1234567920
// [INFO] log order=4 logs=[1-3]
// [INFO] escrow FOO=1866 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=5 owner=u4 group=FOO>BAR:60:0 amountPerExecution=248 rounds=1-3 deposit=744 next=1234567920
// [INFO] log order=5 logs=[1-3]
// [INFO] escrow FOO=2610 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=6 owner=u5 group=FOO>BAR:60:0 amountPerExecution=285 rounds=1-3 deposit=855 next=1234567920
// [INFO] log order=6 logs=[1-3]
// [INFO] escrow FOO=3465 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=7 owner=u6 group=FOO>BAR:60:0 amountPerExecution=322 rounds=1-3 deposit=966 next=1234567920
// [INFO] log order=7 logs=[1-3]
// [INFO] escrow FOO=4431 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=8 owner=u7 group=FOO>BAR:60:0 amountPerExecution=359 rounds=1-3 deposit=1077 next=1234567920
// [INFO] log order=8 logs=[1-3]
// [INFO] escrow FOO=5508 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=9 owner=u8 group=FOO>BAR:60:0 amountPerExecution=396 rounds=1-3 deposit=1188 next=1234567920
// [INFO] log order=9 logs=[1-3]
// [INFO] escrow FOO=6696 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=10 owner=u9 group=FOO>BAR:60:0 amountPerExecution=433 rounds=1-3 deposit=1299 next=1234567920
// [INFO] log order=10 logs=[1-3]
// [INFO] escrow FOO=7995 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=11 owner=u10 group=FOO>BAR:60:0 amountPerExecution=470 rounds=1-3 deposit=1410 next=1234567920
// [INFO] log order=11 logs=[1-3]
// [INFO] escrow FOO=9405 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=12 owner=u11 group=FOO>BAR:60:0 amountPerExecution=507 rounds=1-3 deposit=1521 next=1234567920
// [INFO] log order=12 logs=[1-3]
// [INFO] escrow FOO=10926 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=13 owner=u12 group=FOO>BAR:60:0 amountPerExecution=544 rounds=1-3 deposit=1632 next=1234567920
// [INFO] log order=13 logs=[1-3]
// [INFO] escrow FOO=12558 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=14 owner=u13 group=FOO>BAR:60:0 amountPerExecution=581 rounds=1-3 deposit=1743 next=1234567920
// [INFO] log order=14 logs=[1-3]
// [INFO] escrow FOO=14301 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=15 owner=u14 group=FOO>BAR:60:0 amountPerExecution=618 rounds=1-3 deposit=1854 next=1234567920
// [INFO] log order=15 logs=[1-3]
// [INFO] escrow FOO=16155 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=16 owner=u15 group=FOO>BAR:60:0 amountPerExecution=655 rounds=1-3 deposit=1965 next=1234567920
// [INFO] log order=16 logs=[1-3]
// [INFO] escrow FOO=18120 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=17 owner=u16 group=FOO>BAR:60:0 amountPerExecution=692 rounds=1-3 deposit=2076 next=1234567920
// [INFO] log order=17 logs=[1-3]
// [INFO] escrow FOO=20196 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=18 owner=u17 group=FOO>BAR:60:0 amountPerExecution=729 rounds=1-3 deposit=2187 next=1234567920
// [INFO] log order=18 logs=[1-3]
// [INFO] escrow FOO=22383 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=19 owner=u18 group=FOO>BAR:60:0 amountPerExecution=766 rounds=1-3 deposit=2298 next=1234567920
// [INFO] log order=19 logs=[1-3]
// [INFO] escrow FOO=24681 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=20 owner=u19 group=FOO>BAR:60:0 amountPerExecution=803 rounds=1-3 deposit=2409 next=1234567920
// [INFO] log order=20 logs=[1-3]
// [INFO] escrow FOO=27090 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=21 owner=u20 group=FOO>BAR:60:0 amountPerExecution=840 rounds=1-3 deposit=2520 next=1234567920
// [INFO] log order=21 logs=[1-3]
// [INFO] escrow FOO=29610 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=22 owner=u21 group=FOO>BAR:60:0 amountPerExecution=877 rounds=1-3 deposit=2631 next=1234567920
// [INFO] log order=22 logs=[1-3]
// [INFO] escrow FOO=32241 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=23 owner=u22 group=FOO>BAR:60:0 amountPerExecution=914 rounds=1-3 deposit=2742 next=1234567920
// [INFO] log order=23 logs=[1-3]
// [INFO] escrow FOO=34983 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=24 owner=u23 group=FOO>BAR:60:0 amountPerExecution=951 rounds=1-3 deposit=2853 next=1234567920
// [INFO] log order=24 logs=[1-3]
// [INFO] escrow FOO=37836 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=25 owner=u24 group=FOO>BAR:60:0 amountPerExecution=988 rounds=1-3 deposit=2964 next=1234567920
// [INFO] log order=25 logs=[1-3]
// [INFO] escrow FOO=40800 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=26 owner=u25 group=FOO>BAR:60:0 amountPerExecution=1025 rounds=1-3 deposit=3075 next=1234567920
// [INFO] log order=26 logs=[1-3]
// [INFO] escrow FOO=43875 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=27 owner=u26 group=FOO>BAR:60:0 amountPerExecution=1062 rounds=1-3 deposit=3186 next=1234567920
// [INFO] log order=27 logs=[1-3]
// [INFO] escrow FOO=47061 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=28 owner=u27 group=FOO>BAR:60:0 amountPerExecution=1099 rounds=1-3 deposit=3297 next=1234567920
// [INFO] log order=28 logs=[1-3]
// [INFO] escrow FOO=50358 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=29 owner=u28 group=FOO>BAR:60:0 amountPerExecution=1136 rounds=1-3 deposit=3408 next=1234567920
// [INFO] log order=29 logs=[1-3]
// [INFO] escrow FOO=53766 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=30 owner=u29 group=FOO>BAR:60:0 amountPerExecution=1173 rounds=1-3 deposit=3519 next=1234567920
// [INFO] log order=30 logs=[1-3]
// [INFO] escrow FOO=57285 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=31 owner=u30 group=FOO>BAR:60:0 amountPerExecution=1210 rounds=1-3 deposit=3630 next=1234567920
// [INFO] log order=31 logs=[1-3]
// [INFO] escrow FOO=60915 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=32 owner=u31 group=FOO>BAR:60:0 amountPerExecution=1247 rounds=1-3 deposit=3741 next=1234567920
// [INFO] log order=32 logs=[1-3]
// [INFO] escrow FOO=64656 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=33 owner=u32 group=FOO>BAR:60:0 amountPerExecution=1284 rounds=1-3 deposit=3852 next=1234567920
// [INFO] log order=33 logs=[1-3]
// [INFO] escrow FOO=68508 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=34 owner=u33 group=FOO>BAR:60:0 amountPerExecution=1321 rounds=1-3 deposit=3963 next=1234567920
// [INFO] log order=34 logs=[1-3]
// [INFO] escrow FOO=72471 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=35 owner=u34 group=FOO>BAR:60:0 amountPerExecution=1358 rounds=1-3 deposit=4074 next=1234567920
// [INFO] log order=35 logs=[1-3]
// [INFO] escrow FOO=76545 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=36 owner=u35 group=FOO>BAR:60:0 amountPerExecution=1395 rounds=1-3 deposit=4185 next=1234567920
// [INFO] log order=36 logs=[1-3]
// [INFO] escrow FOO=80730 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=37 owner=u36 group=FOO>BAR:60:0 amountPerExecution=1432 rounds=1-3 deposit=4296 next=1234567920
// [INFO] log order=37 logs=[1-3]
// [INFO] escrow FOO=85026 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=38 owner=u37 group=FOO>BAR:60:0 amountPerExecution=1469 rounds=1-3 deposit=4407 next=1234567920
// [INFO] log order=38 logs=[1-3]
// [INFO] escrow FOO=89433 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=39 owner=u38 group=FOO>BAR:60:0 amountPerExecution=1506 rounds=1-3 deposit=4518 next=1234567920
// [INFO] log order=39 logs=[1-3]
// [INFO] escrow FOO=93951 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=40 owner=u39 group=FOO>BAR:60:0 amountPerExecution=1543 rounds=1-3 deposit=4629 next=1234567920
// [INFO] log order=40 logs=[1-3]
// [INFO] escrow FOO=98580 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=41 owner=u40 group=FOO>BAR:60:0 amountPerExecution=1580 rounds=1-3 deposit=4740 next=1234567920
// [INFO] log order=41 logs=[1-3]
// [INFO] escrow FOO=103320 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=42 owner=u41 group=FOO>BAR:60:0 amountPerExecution=1617 rounds=1-3 deposit=4851 next=1234567920
// [INFO] log order=42 logs=[1-3]
// [INFO] escrow FOO=108171 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=43 owner=u42 group=FOO>BAR:60:0 amountPerExecution=1654 rounds=1-3 deposit=4962 next=1234567920
// [INFO] log order=43 logs=[1-3]
// [INFO] escrow FOO=113133 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=44 owner=u43 group=FOO>BAR:60:0 amountPerExecution=1691 rounds=1-3 deposit=5073 next=1234567920
// [INFO] log order=44 logs=[1-3]
// [INFO] escrow FOO=118206 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=45 owner=u44 group=FOO>BAR:60:0 amountPerExecution=1728 rounds=1-3 deposit=5184 next=1234567920
// [INFO] log order=45 logs=[1-3]
// [INFO] escrow FOO=123390 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=46 owner=u45 group=FOO>BAR:60:0 amountPerExecution=1765 rounds=1-3 deposit=5295 next=1234567920
// [INFO] log order=46 logs=[1-3]
// [INFO] escrow FOO=128685 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=47 owner=u46 group=FOO>BAR:60:0 amountPerExecution=1802 rounds=1-3 deposit=5406 next=1234567920
// [INFO] log order=47 logs=[1-3]
// [INFO] escrow FOO=134091 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=48 owner=u47 group=FOO>BAR:60:0 amountPerExecution=1839 rounds=1-3 deposit=5517 next=1234567920
// [INFO] log order=48 logs=[1-3]
// [INFO] escrow FOO=139608 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=49 owner=u48 group=FOO>BAR:60:0 amountPerExecution=1876 rounds=1-3 deposit=5628 next=1234567920
// [INFO] log order=49 logs=[1-3]
// [INFO] escrow FOO=145236 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=50 owner=u49 group=FOO>BAR:60:0 amountPerExecution=1913 rounds=1-3 deposit=5739 next=1234567920
// [INFO] log order=50 logs=[1-3]
// [INFO] escrow FOO=150975 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=51 owner=u50 group=FOO>BAR:60:0 amountPerExecution=1950 rounds=1-3 deposit=5850 next=1234567920
// [INFO] log order=51 logs=[1-3]
// [INFO] escrow FOO=156825 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=52 owner=u51 group=FOO>BAR:60:0 amountPerExecution=1987 rounds=1-3 deposit=5961 next=1234567920
// [INFO] log order=52 logs=[1-3]
// [INFO] escrow FOO=162786 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=53 owner=u52 group=FOO>BAR:60:0 amountPerExecution=2024 rounds=1-3 deposit=6072 next=1234567920
// [INFO] log order=53 logs=[1-3]
// [INFO] escrow FOO=168858 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=54 owner=u53 group=FOO>BAR:60:0 amountPerExecution=2061 rounds=1-3 deposit=6183 next=1234567920
// [INFO] log order=54 logs=[1-3]
// [INFO] escrow FOO=175041 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=55 owner=u54 group=FOO>BAR:60:0 amountPerExecution=2098 rounds=1-3 deposit=6294 next=1234567920
// [INFO] log order=55 logs=[1-3]
// [INFO] escrow FOO=181335 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=56 owner=u55 group=FOO>BAR:60:0 amountPerExecution=2135 rounds=1-3 deposit=6405 next=1234567920
// [INFO] log order=56 logs=[1-3]
// [INFO] escrow FOO=187740 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=57 owner=u56 group=FOO>BAR:60:0 amountPerExecution=2172 rounds=1-3 deposit=6516 next=1234567920
// [INFO] log order=57 logs=[1-3]
// [INFO] escrow FOO=194256 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=58 owner=u57 group=FOO>BAR:60:0 amountPerExecution=2209 rounds=1-3 deposit=6627 next=1234567920
// [INFO] log order=58 logs=[1-3]
// [INFO] escrow FOO=200883 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=59 owner=u58 group=FOO>BAR:60:0 amountPerExecution=2246 rounds=1-3 deposit=6738 next=1234567920
// [INFO] log order=59 logs=[1-3]
// [INFO] escrow FOO=207621 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=60 owner=u59 group=FOO>BAR:60:0 amountPerExecution=2283 rounds=1-3 deposit=6849 next=1234567920
// [INFO] log order=60 logs=[1-3]
// [INFO] escrow FOO=214470 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=61 owner=u60 group=FOO>BAR:60:0 amountPerExecution=2320 rounds=1-3 deposit=6960 next=1234567920
// [INFO] log order=61 logs=[1-3]
// [INFO] escrow FOO=221430 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=62 owner=u61 group=FOO>BAR:60:0 amountPerExecution=2357 rounds=1-3 deposit=7071 next=1234567920
// [INFO] log order=62 logs=[1-3]
// [INFO] escrow FOO=228501 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=76167 swapOut=75787 routerFee=113 executionFee=378 orderOut=75409 next=1234567980
// [INFO] escrow FOO=152334 BAR=75409 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 2. Default cap 50: maxOrderCount 100 is capped, the cursor continues
// [INFO] page group=FOO>BAR:60:0 after=0 max=100 examined=50 claimed=50 next=50
// [INFO] pay order=1 owner=u0 paid=99 claimedAmount=99 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=1 logs=[1-3]
// [INFO] pay order=2 owner=u1 paid=135 claimedAmount=135 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] pay order=3 owner=u2 paid=172 claimedAmount=172 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=3 logs=[1-3]
// [INFO] pay order=4 owner=u3 paid=208 claimedAmount=208 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=4 logs=[1-3]
// [INFO] pay order=5 owner=u4 paid=245 claimedAmount=245 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=5 logs=[1-3]
// [INFO] pay order=6 owner=u5 paid=282 claimedAmount=282 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=6 logs=[1-3]
// [INFO] pay order=7 owner=u6 paid=318 claimedAmount=318 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=7 logs=[1-3]
// [INFO] pay order=8 owner=u7 paid=355 claimedAmount=355 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=8 logs=[1-3]
// [INFO] pay order=9 owner=u8 paid=392 claimedAmount=392 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=9 logs=[1-3]
// [INFO] pay order=10 owner=u9 paid=428 claimedAmount=428 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=10 logs=[1-3]
// [INFO] pay order=11 owner=u10 paid=465 claimedAmount=465 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=11 logs=[1-3]
// [INFO] pay order=12 owner=u11 paid=501 claimedAmount=501 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=12 logs=[1-3]
// [INFO] pay order=13 owner=u12 paid=538 claimedAmount=538 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=13 logs=[1-3]
// [INFO] pay order=14 owner=u13 paid=575 claimedAmount=575 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=14 logs=[1-3]
// [INFO] pay order=15 owner=u14 paid=611 claimedAmount=611 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=15 logs=[1-3]
// [INFO] pay order=16 owner=u15 paid=648 claimedAmount=648 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=16 logs=[1-3]
// [INFO] pay order=17 owner=u16 paid=685 claimedAmount=685 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=17 logs=[1-3]
// [INFO] pay order=18 owner=u17 paid=721 claimedAmount=721 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=18 logs=[1-3]
// [INFO] pay order=19 owner=u18 paid=758 claimedAmount=758 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=19 logs=[1-3]
// [INFO] pay order=20 owner=u19 paid=795 claimedAmount=795 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=20 logs=[1-3]
// [INFO] pay order=21 owner=u20 paid=831 claimedAmount=831 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=21 logs=[1-3]
// [INFO] pay order=22 owner=u21 paid=868 claimedAmount=868 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=22 logs=[1-3]
// [INFO] pay order=23 owner=u22 paid=904 claimedAmount=904 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=23 logs=[1-3]
// [INFO] pay order=24 owner=u23 paid=941 claimedAmount=941 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=24 logs=[1-3]
// [INFO] pay order=25 owner=u24 paid=978 claimedAmount=978 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=25 logs=[1-3]
// [INFO] pay order=26 owner=u25 paid=1014 claimedAmount=1014 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=26 logs=[1-3]
// [INFO] pay order=27 owner=u26 paid=1051 claimedAmount=1051 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=27 logs=[1-3]
// [INFO] pay order=28 owner=u27 paid=1088 claimedAmount=1088 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=28 logs=[1-3]
// [INFO] pay order=29 owner=u28 paid=1124 claimedAmount=1124 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=29 logs=[1-3]
// [INFO] pay order=30 owner=u29 paid=1161 claimedAmount=1161 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=30 logs=[1-3]
// [INFO] pay order=31 owner=u30 paid=1197 claimedAmount=1197 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=31 logs=[1-3]
// [INFO] pay order=32 owner=u31 paid=1234 claimedAmount=1234 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=32 logs=[1-3]
// [INFO] pay order=33 owner=u32 paid=1271 claimedAmount=1271 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=33 logs=[1-3]
// [INFO] pay order=34 owner=u33 paid=1307 claimedAmount=1307 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=34 logs=[1-3]
// [INFO] pay order=35 owner=u34 paid=1344 claimedAmount=1344 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=35 logs=[1-3]
// [INFO] pay order=36 owner=u35 paid=1381 claimedAmount=1381 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=36 logs=[1-3]
// [INFO] pay order=37 owner=u36 paid=1417 claimedAmount=1417 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=37 logs=[1-3]
// [INFO] pay order=38 owner=u37 paid=1454 claimedAmount=1454 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=38 logs=[1-3]
// [INFO] pay order=39 owner=u38 paid=1491 claimedAmount=1491 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=39 logs=[1-3]
// [INFO] pay order=40 owner=u39 paid=1527 claimedAmount=1527 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=40 logs=[1-3]
// [INFO] pay order=41 owner=u40 paid=1564 claimedAmount=1564 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=41 logs=[1-3]
// [INFO] pay order=42 owner=u41 paid=1600 claimedAmount=1600 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=42 logs=[1-3]
// [INFO] pay order=43 owner=u42 paid=1637 claimedAmount=1637 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=43 logs=[1-3]
// [INFO] pay order=44 owner=u43 paid=1674 claimedAmount=1674 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=44 logs=[1-3]
// [INFO] pay order=45 owner=u44 paid=1710 claimedAmount=1710 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=45 logs=[1-3]
// [INFO] pay order=46 owner=u45 paid=1747 claimedAmount=1747 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=46 logs=[1-3]
// [INFO] pay order=47 owner=u46 paid=1784 claimedAmount=1784 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=47 logs=[1-3]
// [INFO] pay order=48 owner=u47 paid=1820 claimedAmount=1820 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=48 logs=[1-3]
// [INFO] pay order=49 owner=u48 paid=1857 claimedAmount=1857 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=49 logs=[1-3]
// [INFO] pay order=50 owner=u49 paid=1893 claimedAmount=1893 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=50 logs=[1-3]
// [INFO] escrow FOO=152334 BAR=25609 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=63 owner=late group=FOO>BAR:60:0 amountPerExecution=999 rounds=2-4 deposit=2997 next=1234567980
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=155331 BAR=25609 pendingExecutionFee=FOO:0,BAR:0
// [INFO] cancel order=55 owner=u54 refund=4196 paid=2077 claimedAmount=2077
// [INFO] escrow FOO=151135 BAR=23532 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=50 max=100 examined=12 claimed=11 next=0
// [INFO] pay order=51 owner=u50 paid=1930 claimedAmount=1930 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=51 logs=[1-3]
// [INFO] pay order=52 owner=u51 paid=1967 claimedAmount=1967 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=52 logs=[1-3]
// [INFO] pay order=53 owner=u52 paid=2003 claimedAmount=2003 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=53 logs=[1-3]
// [INFO] pay order=54 owner=u53 paid=2040 claimedAmount=2040 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=54 logs=[1-3]
// [INFO] pay order=56 owner=u55 paid=2113 claimedAmount=2113 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=56 logs=[1-3]
// [INFO] pay order=57 owner=u56 paid=2150 claimedAmount=2150 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=57 logs=[1-3]
// [INFO] pay order=58 owner=u57 paid=2187 claimedAmount=2187 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=58 logs=[1-3]
// [INFO] pay order=59 owner=u58 paid=2223 claimedAmount=2223 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=59 logs=[1-3]
// [INFO] pay order=60 owner=u59 paid=2260 claimedAmount=2260 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=60 logs=[1-3]
// [INFO] pay order=61 owner=u60 paid=2296 claimedAmount=2296 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=61 logs=[1-3]
// [INFO] pay order=62 owner=u61 paid=2333 claimedAmount=2333 debtX128=336895939280016917973789380858143409320 status=active
// [INFO] log order=62 logs=[1-3]
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=151135 BAR=30 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=63 max=10 examined=0 claimed=0 next=0
// [INFO] escrow FOO=151135 BAR=30 pendingExecutionFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-004]"
// [SCENARIO] 3. Cap 7: round 2 in 9 pages; the cursor order cancels between pages
// [INFO] config maxClaimBatchSize=7
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=75068 swapOut=74252 routerFee=111 executionFee=371 orderOut=73881 next=1234568040
// [INFO] escrow FOO=76067 BAR=73911 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=100 examined=7 claimed=7 next=7
// [INFO] pay order=1 owner=u0 paid=98 claimedAmount=197 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=1 logs=[1-3]
// [INFO] pay order=2 owner=u1 paid=134 claimedAmount=269 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] pay order=3 owner=u2 paid=171 claimedAmount=343 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=3 logs=[1-3]
// [INFO] pay order=4 owner=u3 paid=207 claimedAmount=415 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=4 logs=[1-3]
// [INFO] pay order=5 owner=u4 paid=244 claimedAmount=489 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=5 logs=[1-3]
// [INFO] pay order=6 owner=u5 paid=280 claimedAmount=562 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=6 logs=[1-3]
// [INFO] pay order=7 owner=u6 paid=316 claimedAmount=634 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=7 logs=[1-3]
// [INFO] escrow FOO=76067 BAR=72461 pendingExecutionFee=FOO:0,BAR:0
// [INFO] cancel order=7 owner=u6 refund=322 paid=0 claimedAmount=634
// [INFO] escrow FOO=75745 BAR=72461 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=7 max=100 examined=7 claimed=7 next=14
// [INFO] pay order=8 owner=u7 paid=353 claimedAmount=708 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=8 logs=[1-3]
// [INFO] pay order=9 owner=u8 paid=389 claimedAmount=781 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=9 logs=[1-3]
// [INFO] pay order=10 owner=u9 paid=426 claimedAmount=854 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=10 logs=[1-3]
// [INFO] pay order=11 owner=u10 paid=462 claimedAmount=927 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=11 logs=[1-3]
// [INFO] pay order=12 owner=u11 paid=498 claimedAmount=999 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=12 logs=[1-3]
// [INFO] pay order=13 owner=u12 paid=535 claimedAmount=1073 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=13 logs=[1-3]
// [INFO] pay order=14 owner=u13 paid=571 claimedAmount=1146 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=14 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=69227 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=14 max=100 examined=7 claimed=7 next=21
// [INFO] pay order=15 owner=u14 paid=608 claimedAmount=1219 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=15 logs=[1-3]
// [INFO] pay order=16 owner=u15 paid=644 claimedAmount=1292 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=16 logs=[1-3]
// [INFO] pay order=17 owner=u16 paid=681 claimedAmount=1366 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=17 logs=[1-3]
// [INFO] pay order=18 owner=u17 paid=717 claimedAmount=1438 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=18 logs=[1-3]
// [INFO] pay order=19 owner=u18 paid=753 claimedAmount=1511 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=19 logs=[1-3]
// [INFO] pay order=20 owner=u19 paid=790 claimedAmount=1585 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=20 logs=[1-3]
// [INFO] pay order=21 owner=u20 paid=826 claimedAmount=1657 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=21 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=64208 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=21 max=100 examined=7 claimed=7 next=28
// [INFO] pay order=22 owner=u21 paid=863 claimedAmount=1731 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=22 logs=[1-3]
// [INFO] pay order=23 owner=u22 paid=899 claimedAmount=1803 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=23 logs=[1-3]
// [INFO] pay order=24 owner=u23 paid=935 claimedAmount=1876 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=24 logs=[1-3]
// [INFO] pay order=25 owner=u24 paid=972 claimedAmount=1950 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=25 logs=[1-3]
// [INFO] pay order=26 owner=u25 paid=1008 claimedAmount=2022 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=26 logs=[1-3]
// [INFO] pay order=27 owner=u26 paid=1045 claimedAmount=2096 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=27 logs=[1-3]
// [INFO] pay order=28 owner=u27 paid=1081 claimedAmount=2169 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=28 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=57405 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=28 max=100 examined=7 claimed=7 next=35
// [INFO] pay order=29 owner=u28 paid=1118 claimedAmount=2242 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=29 logs=[1-3]
// [INFO] pay order=30 owner=u29 paid=1154 claimedAmount=2315 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=30 logs=[1-3]
// [INFO] pay order=31 owner=u30 paid=1190 claimedAmount=2387 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=31 logs=[1-3]
// [INFO] pay order=32 owner=u31 paid=1227 claimedAmount=2461 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=32 logs=[1-3]
// [INFO] pay order=33 owner=u32 paid=1263 claimedAmount=2534 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=33 logs=[1-3]
// [INFO] pay order=34 owner=u33 paid=1300 claimedAmount=2607 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=34 logs=[1-3]
// [INFO] pay order=35 owner=u34 paid=1336 claimedAmount=2680 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=35 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=48817 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=35 max=100 examined=7 claimed=7 next=42
// [INFO] pay order=36 owner=u35 paid=1372 claimedAmount=2753 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=36 logs=[1-3]
// [INFO] pay order=37 owner=u36 paid=1409 claimedAmount=2826 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=37 logs=[1-3]
// [INFO] pay order=38 owner=u37 paid=1445 claimedAmount=2899 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=38 logs=[1-3]
// [INFO] pay order=39 owner=u38 paid=1482 claimedAmount=2973 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=39 logs=[1-3]
// [INFO] pay order=40 owner=u39 paid=1518 claimedAmount=3045 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=40 logs=[1-3]
// [INFO] pay order=41 owner=u40 paid=1555 claimedAmount=3119 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=41 logs=[1-3]
// [INFO] pay order=42 owner=u41 paid=1591 claimedAmount=3191 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=42 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=38445 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=42 max=100 examined=7 claimed=7 next=49
// [INFO] pay order=43 owner=u42 paid=1627 claimedAmount=3264 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=43 logs=[1-3]
// [INFO] pay order=44 owner=u43 paid=1664 claimedAmount=3338 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=44 logs=[1-3]
// [INFO] pay order=45 owner=u44 paid=1700 claimedAmount=3410 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=45 logs=[1-3]
// [INFO] pay order=46 owner=u45 paid=1737 claimedAmount=3484 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=46 logs=[1-3]
// [INFO] pay order=47 owner=u46 paid=1773 claimedAmount=3557 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=47 logs=[1-3]
// [INFO] pay order=48 owner=u47 paid=1809 claimedAmount=3629 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=48 logs=[1-3]
// [INFO] pay order=49 owner=u48 paid=1846 claimedAmount=3703 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=49 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=26289 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=49 max=100 examined=7 claimed=7 next=57
// [INFO] pay order=50 owner=u49 paid=1882 claimedAmount=3775 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=50 logs=[1-3]
// [INFO] pay order=51 owner=u50 paid=1919 claimedAmount=3849 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=51 logs=[1-3]
// [INFO] pay order=52 owner=u51 paid=1955 claimedAmount=3922 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=52 logs=[1-3]
// [INFO] pay order=53 owner=u52 paid=1991 claimedAmount=3994 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=53 logs=[1-3]
// [INFO] pay order=54 owner=u53 paid=2028 claimedAmount=4068 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=54 logs=[1-3]
// [INFO] pay order=56 owner=u55 paid=2101 claimedAmount=4214 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=56 logs=[1-3]
// [INFO] pay order=57 owner=u56 paid=2137 claimedAmount=4287 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=57 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=12276 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=57 max=100 examined=6 claimed=6 next=0
// [INFO] pay order=58 owner=u57 paid=2174 claimedAmount=4361 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=58 logs=[1-3]
// [INFO] pay order=59 owner=u58 paid=2210 claimedAmount=4433 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=59 logs=[1-3]
// [INFO] pay order=60 owner=u59 paid=2246 claimedAmount=4506 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=60 logs=[1-3]
// [INFO] pay order=61 owner=u60 paid=2283 claimedAmount=4579 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=61 logs=[1-3]
// [INFO] pay order=62 owner=u61 paid=2319 claimedAmount=4652 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=62 logs=[1-3]
// [INFO] pay order=63 owner=late paid=983 claimedAmount=983 debtX128=671797649069619073607848891857057290475 status=active
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=75745 BAR=61 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 4. maxOrderCount 5 below the cap: round 3 in 13 pages, originals complete
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=74746 swapOut=73502 routerFee=110 executionFee=367 orderOut=73135 next=1234568100
// [INFO] escrow FOO=999 BAR=73196 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=5 examined=5 claimed=5 next=5
// [INFO] pay order=1 owner=u0 paid=97 claimedAmount=294 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=2 owner=u1 paid=134 claimedAmount=403 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=3 owner=u2 paid=170 claimedAmount=513 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=4 owner=u3 paid=206 claimedAmount=621 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=5 owner=u4 paid=242 claimedAmount=731 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=72347 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=5 max=5 examined=5 claimed=5 next=11
// [INFO] pay order=6 owner=u5 paid=278 claimedAmount=840 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=8 owner=u7 paid=351 claimedAmount=1059 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=9 owner=u8 paid=387 claimedAmount=1168 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=10 owner=u9 paid=423 claimedAmount=1277 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=11 owner=u10 paid=459 claimedAmount=1386 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=70449 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=11 max=5 examined=5 claimed=5 next=16
// [INFO] pay order=12 owner=u11 paid=496 claimedAmount=1495 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=13 owner=u12 paid=532 claimedAmount=1605 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=14 owner=u13 paid=568 claimedAmount=1714 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=15 owner=u14 paid=604 claimedAmount=1823 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=16 owner=u15 paid=640 claimedAmount=1932 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=67609 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=16 max=5 examined=5 claimed=5 next=21
// [INFO] pay order=17 owner=u16 paid=677 claimedAmount=2043 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=18 owner=u17 paid=713 claimedAmount=2151 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=19 owner=u18 paid=749 claimedAmount=2260 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=20 owner=u19 paid=785 claimedAmount=2370 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=21 owner=u20 paid=821 claimedAmount=2478 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=63864 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=21 max=5 examined=5 claimed=5 next=26
// [INFO] pay order=22 owner=u21 paid=858 claimedAmount=2589 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=23 owner=u22 paid=894 claimedAmount=2697 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=24 owner=u23 paid=930 claimedAmount=2806 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=25 owner=u24 paid=966 claimedAmount=2916 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=26 owner=u25 paid=1002 claimedAmount=3024 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=59214 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=26 max=5 examined=5 claimed=5 next=31
// [INFO] pay order=27 owner=u26 paid=1039 claimedAmount=3135 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=28 owner=u27 paid=1075 claimedAmount=3244 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=29 owner=u28 paid=1111 claimedAmount=3353 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=30 owner=u29 paid=1147 claimedAmount=3462 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=31 owner=u30 paid=1183 claimedAmount=3570 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=53659 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=31 max=5 examined=5 claimed=5 next=36
// [INFO] pay order=32 owner=u31 paid=1220 claimedAmount=3681 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=33 owner=u32 paid=1256 claimedAmount=3790 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=34 owner=u33 paid=1292 claimedAmount=3899 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=35 owner=u34 paid=1328 claimedAmount=4008 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=36 owner=u35 paid=1364 claimedAmount=4117 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=47199 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=36 max=5 examined=5 claimed=5 next=41
// [INFO] pay order=37 owner=u36 paid=1401 claimedAmount=4227 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=38 owner=u37 paid=1437 claimedAmount=4336 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=39 owner=u38 paid=1473 claimedAmount=4446 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=40 owner=u39 paid=1509 claimedAmount=4554 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=41 owner=u40 paid=1545 claimedAmount=4664 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=39834 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=41 max=5 examined=5 claimed=5 next=46
// [INFO] pay order=42 owner=u41 paid=1582 claimedAmount=4773 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=43 owner=u42 paid=1618 claimedAmount=4882 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=44 owner=u43 paid=1654 claimedAmount=4992 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=45 owner=u44 paid=1690 claimedAmount=5100 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=46 owner=u45 paid=1726 claimedAmount=5210 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=31564 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=46 max=5 examined=5 claimed=5 next=51
// [INFO] pay order=47 owner=u46 paid=1763 claimedAmount=5320 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=48 owner=u47 paid=1799 claimedAmount=5428 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=49 owner=u48 paid=1835 claimedAmount=5538 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=50 owner=u49 paid=1871 claimedAmount=5646 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=51 owner=u50 paid=1907 claimedAmount=5756 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=22389 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=51 max=5 examined=5 claimed=5 next=57
// [INFO] pay order=52 owner=u51 paid=1944 claimedAmount=5866 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=53 owner=u52 paid=1980 claimedAmount=5974 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=54 owner=u53 paid=2016 claimedAmount=6084 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=56 owner=u55 paid=2088 claimedAmount=6302 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=57 owner=u56 paid=2125 claimedAmount=6412 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=12236 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=57 max=5 examined=5 claimed=5 next=62
// [INFO] pay order=58 owner=u57 paid=2161 claimedAmount=6522 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=59 owner=u58 paid=2197 claimedAmount=6630 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=60 owner=u59 paid=2233 claimedAmount=6739 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=61 owner=u60 paid=2269 claimedAmount=6848 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] pay order=62 owner=u61 paid=2306 claimedAmount=6958 debtX128=1004745912585564201446046279202498760852 status=completed
// [INFO] escrow FOO=999 BAR=1070 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=62 max=5 examined=1 claimed=1 next=0
// [INFO] pay order=63 owner=late paid=977 claimedAmount=1960 debtX128=1004745912585564201446046279202498760852 status=active
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=999 BAR=93 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 5. The late order finishes; one page completes it
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=999 swapOut=979 routerFee=1 executionFee=4 orderOut=975 next=1234568160
// [INFO] escrow FOO=0 BAR=1068 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=5 examined=1 claimed=1 next=0
// [INFO] pay order=63 owner=late paid=974 claimedAmount=2934 debtX128=1336853327748642281402793268437707976236 status=completed
// [INFO] escrow FOO=0 BAR=94 pendingExecutionFee=FOO:0,BAR:0
// [INFO] total out 223400 paid 223306 dust 94 orders 63
// [SCENARIO] done
