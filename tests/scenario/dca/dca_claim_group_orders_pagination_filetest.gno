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
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=10
// [INFO] config protocolFeeRate=50
// [SCENARIO] 1. 62 orders join one group
// [INFO] create order=1 owner=u0 group=FOO>BAR:60:0 amountPerExecution=100 rounds=1-3 deposit=300 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=300 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=u1 group=FOO>BAR:60:0 amountPerExecution=137 rounds=1-3 deposit=411 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=711 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=u2 group=FOO>BAR:60:0 amountPerExecution=174 rounds=1-3 deposit=522 next=1234567920
// [INFO] log order=3 logs=[1-3]
// [INFO] escrow FOO=1233 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=4 owner=u3 group=FOO>BAR:60:0 amountPerExecution=211 rounds=1-3 deposit=633 next=1234567920
// [INFO] log order=4 logs=[1-3]
// [INFO] escrow FOO=1866 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=5 owner=u4 group=FOO>BAR:60:0 amountPerExecution=248 rounds=1-3 deposit=744 next=1234567920
// [INFO] log order=5 logs=[1-3]
// [INFO] escrow FOO=2610 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=6 owner=u5 group=FOO>BAR:60:0 amountPerExecution=285 rounds=1-3 deposit=855 next=1234567920
// [INFO] log order=6 logs=[1-3]
// [INFO] escrow FOO=3465 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=7 owner=u6 group=FOO>BAR:60:0 amountPerExecution=322 rounds=1-3 deposit=966 next=1234567920
// [INFO] log order=7 logs=[1-3]
// [INFO] escrow FOO=4431 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=8 owner=u7 group=FOO>BAR:60:0 amountPerExecution=359 rounds=1-3 deposit=1077 next=1234567920
// [INFO] log order=8 logs=[1-3]
// [INFO] escrow FOO=5508 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=9 owner=u8 group=FOO>BAR:60:0 amountPerExecution=396 rounds=1-3 deposit=1188 next=1234567920
// [INFO] log order=9 logs=[1-3]
// [INFO] escrow FOO=6696 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=10 owner=u9 group=FOO>BAR:60:0 amountPerExecution=433 rounds=1-3 deposit=1299 next=1234567920
// [INFO] log order=10 logs=[1-3]
// [INFO] escrow FOO=7995 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=11 owner=u10 group=FOO>BAR:60:0 amountPerExecution=470 rounds=1-3 deposit=1410 next=1234567920
// [INFO] log order=11 logs=[1-3]
// [INFO] escrow FOO=9405 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=12 owner=u11 group=FOO>BAR:60:0 amountPerExecution=507 rounds=1-3 deposit=1521 next=1234567920
// [INFO] log order=12 logs=[1-3]
// [INFO] escrow FOO=10926 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=13 owner=u12 group=FOO>BAR:60:0 amountPerExecution=544 rounds=1-3 deposit=1632 next=1234567920
// [INFO] log order=13 logs=[1-3]
// [INFO] escrow FOO=12558 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=14 owner=u13 group=FOO>BAR:60:0 amountPerExecution=581 rounds=1-3 deposit=1743 next=1234567920
// [INFO] log order=14 logs=[1-3]
// [INFO] escrow FOO=14301 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=15 owner=u14 group=FOO>BAR:60:0 amountPerExecution=618 rounds=1-3 deposit=1854 next=1234567920
// [INFO] log order=15 logs=[1-3]
// [INFO] escrow FOO=16155 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=16 owner=u15 group=FOO>BAR:60:0 amountPerExecution=655 rounds=1-3 deposit=1965 next=1234567920
// [INFO] log order=16 logs=[1-3]
// [INFO] escrow FOO=18120 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=17 owner=u16 group=FOO>BAR:60:0 amountPerExecution=692 rounds=1-3 deposit=2076 next=1234567920
// [INFO] log order=17 logs=[1-3]
// [INFO] escrow FOO=20196 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=18 owner=u17 group=FOO>BAR:60:0 amountPerExecution=729 rounds=1-3 deposit=2187 next=1234567920
// [INFO] log order=18 logs=[1-3]
// [INFO] escrow FOO=22383 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=19 owner=u18 group=FOO>BAR:60:0 amountPerExecution=766 rounds=1-3 deposit=2298 next=1234567920
// [INFO] log order=19 logs=[1-3]
// [INFO] escrow FOO=24681 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=20 owner=u19 group=FOO>BAR:60:0 amountPerExecution=803 rounds=1-3 deposit=2409 next=1234567920
// [INFO] log order=20 logs=[1-3]
// [INFO] escrow FOO=27090 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=21 owner=u20 group=FOO>BAR:60:0 amountPerExecution=840 rounds=1-3 deposit=2520 next=1234567920
// [INFO] log order=21 logs=[1-3]
// [INFO] escrow FOO=29610 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=22 owner=u21 group=FOO>BAR:60:0 amountPerExecution=877 rounds=1-3 deposit=2631 next=1234567920
// [INFO] log order=22 logs=[1-3]
// [INFO] escrow FOO=32241 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=23 owner=u22 group=FOO>BAR:60:0 amountPerExecution=914 rounds=1-3 deposit=2742 next=1234567920
// [INFO] log order=23 logs=[1-3]
// [INFO] escrow FOO=34983 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=24 owner=u23 group=FOO>BAR:60:0 amountPerExecution=951 rounds=1-3 deposit=2853 next=1234567920
// [INFO] log order=24 logs=[1-3]
// [INFO] escrow FOO=37836 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=25 owner=u24 group=FOO>BAR:60:0 amountPerExecution=988 rounds=1-3 deposit=2964 next=1234567920
// [INFO] log order=25 logs=[1-3]
// [INFO] escrow FOO=40800 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=26 owner=u25 group=FOO>BAR:60:0 amountPerExecution=1025 rounds=1-3 deposit=3075 next=1234567920
// [INFO] log order=26 logs=[1-3]
// [INFO] escrow FOO=43875 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=27 owner=u26 group=FOO>BAR:60:0 amountPerExecution=1062 rounds=1-3 deposit=3186 next=1234567920
// [INFO] log order=27 logs=[1-3]
// [INFO] escrow FOO=47061 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=28 owner=u27 group=FOO>BAR:60:0 amountPerExecution=1099 rounds=1-3 deposit=3297 next=1234567920
// [INFO] log order=28 logs=[1-3]
// [INFO] escrow FOO=50358 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=29 owner=u28 group=FOO>BAR:60:0 amountPerExecution=1136 rounds=1-3 deposit=3408 next=1234567920
// [INFO] log order=29 logs=[1-3]
// [INFO] escrow FOO=53766 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=30 owner=u29 group=FOO>BAR:60:0 amountPerExecution=1173 rounds=1-3 deposit=3519 next=1234567920
// [INFO] log order=30 logs=[1-3]
// [INFO] escrow FOO=57285 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=31 owner=u30 group=FOO>BAR:60:0 amountPerExecution=1210 rounds=1-3 deposit=3630 next=1234567920
// [INFO] log order=31 logs=[1-3]
// [INFO] escrow FOO=60915 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=32 owner=u31 group=FOO>BAR:60:0 amountPerExecution=1247 rounds=1-3 deposit=3741 next=1234567920
// [INFO] log order=32 logs=[1-3]
// [INFO] escrow FOO=64656 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=33 owner=u32 group=FOO>BAR:60:0 amountPerExecution=1284 rounds=1-3 deposit=3852 next=1234567920
// [INFO] log order=33 logs=[1-3]
// [INFO] escrow FOO=68508 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=34 owner=u33 group=FOO>BAR:60:0 amountPerExecution=1321 rounds=1-3 deposit=3963 next=1234567920
// [INFO] log order=34 logs=[1-3]
// [INFO] escrow FOO=72471 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=35 owner=u34 group=FOO>BAR:60:0 amountPerExecution=1358 rounds=1-3 deposit=4074 next=1234567920
// [INFO] log order=35 logs=[1-3]
// [INFO] escrow FOO=76545 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=36 owner=u35 group=FOO>BAR:60:0 amountPerExecution=1395 rounds=1-3 deposit=4185 next=1234567920
// [INFO] log order=36 logs=[1-3]
// [INFO] escrow FOO=80730 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=37 owner=u36 group=FOO>BAR:60:0 amountPerExecution=1432 rounds=1-3 deposit=4296 next=1234567920
// [INFO] log order=37 logs=[1-3]
// [INFO] escrow FOO=85026 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=38 owner=u37 group=FOO>BAR:60:0 amountPerExecution=1469 rounds=1-3 deposit=4407 next=1234567920
// [INFO] log order=38 logs=[1-3]
// [INFO] escrow FOO=89433 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=39 owner=u38 group=FOO>BAR:60:0 amountPerExecution=1506 rounds=1-3 deposit=4518 next=1234567920
// [INFO] log order=39 logs=[1-3]
// [INFO] escrow FOO=93951 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=40 owner=u39 group=FOO>BAR:60:0 amountPerExecution=1543 rounds=1-3 deposit=4629 next=1234567920
// [INFO] log order=40 logs=[1-3]
// [INFO] escrow FOO=98580 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=41 owner=u40 group=FOO>BAR:60:0 amountPerExecution=1580 rounds=1-3 deposit=4740 next=1234567920
// [INFO] log order=41 logs=[1-3]
// [INFO] escrow FOO=103320 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=42 owner=u41 group=FOO>BAR:60:0 amountPerExecution=1617 rounds=1-3 deposit=4851 next=1234567920
// [INFO] log order=42 logs=[1-3]
// [INFO] escrow FOO=108171 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=43 owner=u42 group=FOO>BAR:60:0 amountPerExecution=1654 rounds=1-3 deposit=4962 next=1234567920
// [INFO] log order=43 logs=[1-3]
// [INFO] escrow FOO=113133 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=44 owner=u43 group=FOO>BAR:60:0 amountPerExecution=1691 rounds=1-3 deposit=5073 next=1234567920
// [INFO] log order=44 logs=[1-3]
// [INFO] escrow FOO=118206 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=45 owner=u44 group=FOO>BAR:60:0 amountPerExecution=1728 rounds=1-3 deposit=5184 next=1234567920
// [INFO] log order=45 logs=[1-3]
// [INFO] escrow FOO=123390 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=46 owner=u45 group=FOO>BAR:60:0 amountPerExecution=1765 rounds=1-3 deposit=5295 next=1234567920
// [INFO] log order=46 logs=[1-3]
// [INFO] escrow FOO=128685 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=47 owner=u46 group=FOO>BAR:60:0 amountPerExecution=1802 rounds=1-3 deposit=5406 next=1234567920
// [INFO] log order=47 logs=[1-3]
// [INFO] escrow FOO=134091 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=48 owner=u47 group=FOO>BAR:60:0 amountPerExecution=1839 rounds=1-3 deposit=5517 next=1234567920
// [INFO] log order=48 logs=[1-3]
// [INFO] escrow FOO=139608 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=49 owner=u48 group=FOO>BAR:60:0 amountPerExecution=1876 rounds=1-3 deposit=5628 next=1234567920
// [INFO] log order=49 logs=[1-3]
// [INFO] escrow FOO=145236 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=50 owner=u49 group=FOO>BAR:60:0 amountPerExecution=1913 rounds=1-3 deposit=5739 next=1234567920
// [INFO] log order=50 logs=[1-3]
// [INFO] escrow FOO=150975 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=51 owner=u50 group=FOO>BAR:60:0 amountPerExecution=1950 rounds=1-3 deposit=5850 next=1234567920
// [INFO] log order=51 logs=[1-3]
// [INFO] escrow FOO=156825 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=52 owner=u51 group=FOO>BAR:60:0 amountPerExecution=1987 rounds=1-3 deposit=5961 next=1234567920
// [INFO] log order=52 logs=[1-3]
// [INFO] escrow FOO=162786 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=53 owner=u52 group=FOO>BAR:60:0 amountPerExecution=2024 rounds=1-3 deposit=6072 next=1234567920
// [INFO] log order=53 logs=[1-3]
// [INFO] escrow FOO=168858 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=54 owner=u53 group=FOO>BAR:60:0 amountPerExecution=2061 rounds=1-3 deposit=6183 next=1234567920
// [INFO] log order=54 logs=[1-3]
// [INFO] escrow FOO=175041 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=55 owner=u54 group=FOO>BAR:60:0 amountPerExecution=2098 rounds=1-3 deposit=6294 next=1234567920
// [INFO] log order=55 logs=[1-3]
// [INFO] escrow FOO=181335 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=56 owner=u55 group=FOO>BAR:60:0 amountPerExecution=2135 rounds=1-3 deposit=6405 next=1234567920
// [INFO] log order=56 logs=[1-3]
// [INFO] escrow FOO=187740 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=57 owner=u56 group=FOO>BAR:60:0 amountPerExecution=2172 rounds=1-3 deposit=6516 next=1234567920
// [INFO] log order=57 logs=[1-3]
// [INFO] escrow FOO=194256 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=58 owner=u57 group=FOO>BAR:60:0 amountPerExecution=2209 rounds=1-3 deposit=6627 next=1234567920
// [INFO] log order=58 logs=[1-3]
// [INFO] escrow FOO=200883 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=59 owner=u58 group=FOO>BAR:60:0 amountPerExecution=2246 rounds=1-3 deposit=6738 next=1234567920
// [INFO] log order=59 logs=[1-3]
// [INFO] escrow FOO=207621 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=60 owner=u59 group=FOO>BAR:60:0 amountPerExecution=2283 rounds=1-3 deposit=6849 next=1234567920
// [INFO] log order=60 logs=[1-3]
// [INFO] escrow FOO=214470 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=61 owner=u60 group=FOO>BAR:60:0 amountPerExecution=2320 rounds=1-3 deposit=6960 next=1234567920
// [INFO] log order=61 logs=[1-3]
// [INFO] escrow FOO=221430 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=62 owner=u61 group=FOO>BAR:60:0 amountPerExecution=2357 rounds=1-3 deposit=7071 next=1234567920
// [INFO] log order=62 logs=[1-3]
// [INFO] escrow FOO=228501 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=76167 swapOut=75787 routerFee=113 executionFee=75 protocolFee=378 orderOut=75334 next=1234567980
// [INFO] escrow FOO=152334 BAR=75334 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. Default cap 50: maxOrderCount 100 is capped, the cursor continues
// [INFO] page group=FOO>BAR:60:0 after=0 max=100 examined=50 claimed=50 next=50
// [INFO] pay order=1 owner=u0 paid=98 claimedAmount=98 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=1 logs=[1-3]
// [INFO] pay order=2 owner=u1 paid=135 claimedAmount=135 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] pay order=3 owner=u2 paid=172 claimedAmount=172 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=3 logs=[1-3]
// [INFO] pay order=4 owner=u3 paid=208 claimedAmount=208 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=4 logs=[1-3]
// [INFO] pay order=5 owner=u4 paid=245 claimedAmount=245 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=5 logs=[1-3]
// [INFO] pay order=6 owner=u5 paid=281 claimedAmount=281 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=6 logs=[1-3]
// [INFO] pay order=7 owner=u6 paid=318 claimedAmount=318 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=7 logs=[1-3]
// [INFO] pay order=8 owner=u7 paid=355 claimedAmount=355 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=8 logs=[1-3]
// [INFO] pay order=9 owner=u8 paid=391 claimedAmount=391 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=9 logs=[1-3]
// [INFO] pay order=10 owner=u9 paid=428 claimedAmount=428 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=10 logs=[1-3]
// [INFO] pay order=11 owner=u10 paid=464 claimedAmount=464 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=11 logs=[1-3]
// [INFO] pay order=12 owner=u11 paid=501 claimedAmount=501 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=12 logs=[1-3]
// [INFO] pay order=13 owner=u12 paid=538 claimedAmount=538 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=13 logs=[1-3]
// [INFO] pay order=14 owner=u13 paid=574 claimedAmount=574 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=14 logs=[1-3]
// [INFO] pay order=15 owner=u14 paid=611 claimedAmount=611 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=15 logs=[1-3]
// [INFO] pay order=16 owner=u15 paid=647 claimedAmount=647 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=16 logs=[1-3]
// [INFO] pay order=17 owner=u16 paid=684 claimedAmount=684 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=17 logs=[1-3]
// [INFO] pay order=18 owner=u17 paid=721 claimedAmount=721 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=18 logs=[1-3]
// [INFO] pay order=19 owner=u18 paid=757 claimedAmount=757 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=19 logs=[1-3]
// [INFO] pay order=20 owner=u19 paid=794 claimedAmount=794 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=20 logs=[1-3]
// [INFO] pay order=21 owner=u20 paid=830 claimedAmount=830 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=21 logs=[1-3]
// [INFO] pay order=22 owner=u21 paid=867 claimedAmount=867 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=22 logs=[1-3]
// [INFO] pay order=23 owner=u22 paid=904 claimedAmount=904 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=23 logs=[1-3]
// [INFO] pay order=24 owner=u23 paid=940 claimedAmount=940 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=24 logs=[1-3]
// [INFO] pay order=25 owner=u24 paid=977 claimedAmount=977 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=25 logs=[1-3]
// [INFO] pay order=26 owner=u25 paid=1013 claimedAmount=1013 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=26 logs=[1-3]
// [INFO] pay order=27 owner=u26 paid=1050 claimedAmount=1050 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=27 logs=[1-3]
// [INFO] pay order=28 owner=u27 paid=1086 claimedAmount=1086 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=28 logs=[1-3]
// [INFO] pay order=29 owner=u28 paid=1123 claimedAmount=1123 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=29 logs=[1-3]
// [INFO] pay order=30 owner=u29 paid=1160 claimedAmount=1160 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=30 logs=[1-3]
// [INFO] pay order=31 owner=u30 paid=1196 claimedAmount=1196 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=31 logs=[1-3]
// [INFO] pay order=32 owner=u31 paid=1233 claimedAmount=1233 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=32 logs=[1-3]
// [INFO] pay order=33 owner=u32 paid=1269 claimedAmount=1269 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=33 logs=[1-3]
// [INFO] pay order=34 owner=u33 paid=1306 claimedAmount=1306 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=34 logs=[1-3]
// [INFO] pay order=35 owner=u34 paid=1343 claimedAmount=1343 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=35 logs=[1-3]
// [INFO] pay order=36 owner=u35 paid=1379 claimedAmount=1379 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=36 logs=[1-3]
// [INFO] pay order=37 owner=u36 paid=1416 claimedAmount=1416 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=37 logs=[1-3]
// [INFO] pay order=38 owner=u37 paid=1452 claimedAmount=1452 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=38 logs=[1-3]
// [INFO] pay order=39 owner=u38 paid=1489 claimedAmount=1489 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=39 logs=[1-3]
// [INFO] pay order=40 owner=u39 paid=1526 claimedAmount=1526 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=40 logs=[1-3]
// [INFO] pay order=41 owner=u40 paid=1562 claimedAmount=1562 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=41 logs=[1-3]
// [INFO] pay order=42 owner=u41 paid=1599 claimedAmount=1599 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=42 logs=[1-3]
// [INFO] pay order=43 owner=u42 paid=1635 claimedAmount=1635 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=43 logs=[1-3]
// [INFO] pay order=44 owner=u43 paid=1672 claimedAmount=1672 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=44 logs=[1-3]
// [INFO] pay order=45 owner=u44 paid=1709 claimedAmount=1709 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=45 logs=[1-3]
// [INFO] pay order=46 owner=u45 paid=1745 claimedAmount=1745 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=46 logs=[1-3]
// [INFO] pay order=47 owner=u46 paid=1782 claimedAmount=1782 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=47 logs=[1-3]
// [INFO] pay order=48 owner=u47 paid=1818 claimedAmount=1818 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=48 logs=[1-3]
// [INFO] pay order=49 owner=u48 paid=1855 claimedAmount=1855 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=49 logs=[1-3]
// [INFO] pay order=50 owner=u49 paid=1892 claimedAmount=1892 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=50 logs=[1-3]
// [INFO] escrow FOO=152334 BAR=25584 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=63 owner=late group=FOO>BAR:60:0 amountPerExecution=999 rounds=2-4 deposit=2997 next=1234567980
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=155331 BAR=25584 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=55 owner=u54 refund=4196 paid=2075 claimedAmount=2075
// [INFO] escrow FOO=151135 BAR=23509 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=50 max=100 examined=12 claimed=11 next=0
// [INFO] pay order=51 owner=u50 paid=1928 claimedAmount=1928 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=51 logs=[1-3]
// [INFO] pay order=52 owner=u51 paid=1965 claimedAmount=1965 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=52 logs=[1-3]
// [INFO] pay order=53 owner=u52 paid=2001 claimedAmount=2001 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=53 logs=[1-3]
// [INFO] pay order=54 owner=u53 paid=2038 claimedAmount=2038 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=54 logs=[1-3]
// [INFO] pay order=56 owner=u55 paid=2111 claimedAmount=2111 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=56 logs=[1-3]
// [INFO] pay order=57 owner=u56 paid=2148 claimedAmount=2148 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=57 logs=[1-3]
// [INFO] pay order=58 owner=u57 paid=2184 claimedAmount=2184 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=58 logs=[1-3]
// [INFO] pay order=59 owner=u58 paid=2221 claimedAmount=2221 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=59 logs=[1-3]
// [INFO] pay order=60 owner=u59 paid=2258 claimedAmount=2258 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=60 logs=[1-3]
// [INFO] pay order=61 owner=u60 paid=2294 claimedAmount=2294 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=61 logs=[1-3]
// [INFO] pay order=62 owner=u61 paid=2331 claimedAmount=2331 debtX128=336560870582036553974160235748615889319 status=active
// [INFO] log order=62 logs=[1-3]
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=151135 BAR=30 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=63 max=10 examined=0 claimed=0 next=0
// [INFO] escrow FOO=151135 BAR=30 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-004]"
// [SCENARIO] 3. Cap 7: round 2 in 9 pages; the cursor order cancels between pages
// [INFO] config maxClaimBatchSize=7
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=75068 swapOut=74252 routerFee=111 executionFee=74 protocolFee=371 orderOut=73807 next=1234568040
// [INFO] escrow FOO=76067 BAR=73837 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=100 examined=7 claimed=7 next=7
// [INFO] pay order=1 owner=u0 paid=98 claimedAmount=196 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=1 logs=[1-3]
// [INFO] pay order=2 owner=u1 paid=134 claimedAmount=269 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] pay order=3 owner=u2 paid=171 claimedAmount=343 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=3 logs=[1-3]
// [INFO] pay order=4 owner=u3 paid=207 claimedAmount=415 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=4 logs=[1-3]
// [INFO] pay order=5 owner=u4 paid=243 claimedAmount=488 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=5 logs=[1-3]
// [INFO] pay order=6 owner=u5 paid=280 claimedAmount=561 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=6 logs=[1-3]
// [INFO] pay order=7 owner=u6 paid=316 claimedAmount=634 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=7 logs=[1-3]
// [INFO] escrow FOO=76067 BAR=72388 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=7 owner=u6 refund=322 paid=0 claimedAmount=634
// [INFO] escrow FOO=75745 BAR=72388 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=7 max=100 examined=7 claimed=7 next=14
// [INFO] pay order=8 owner=u7 paid=352 claimedAmount=707 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=8 logs=[1-3]
// [INFO] pay order=9 owner=u8 paid=389 claimedAmount=780 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=9 logs=[1-3]
// [INFO] pay order=10 owner=u9 paid=425 claimedAmount=853 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=10 logs=[1-3]
// [INFO] pay order=11 owner=u10 paid=462 claimedAmount=926 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=11 logs=[1-3]
// [INFO] pay order=12 owner=u11 paid=498 claimedAmount=999 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=12 logs=[1-3]
// [INFO] pay order=13 owner=u12 paid=534 claimedAmount=1072 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=13 logs=[1-3]
// [INFO] pay order=14 owner=u13 paid=571 claimedAmount=1145 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=14 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=69157 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=14 max=100 examined=7 claimed=7 next=21
// [INFO] pay order=15 owner=u14 paid=607 claimedAmount=1218 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=15 logs=[1-3]
// [INFO] pay order=16 owner=u15 paid=643 claimedAmount=1290 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=16 logs=[1-3]
// [INFO] pay order=17 owner=u16 paid=680 claimedAmount=1364 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=17 logs=[1-3]
// [INFO] pay order=18 owner=u17 paid=716 claimedAmount=1437 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=18 logs=[1-3]
// [INFO] pay order=19 owner=u18 paid=753 claimedAmount=1510 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=19 logs=[1-3]
// [INFO] pay order=20 owner=u19 paid=789 claimedAmount=1583 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=20 logs=[1-3]
// [INFO] pay order=21 owner=u20 paid=825 claimedAmount=1655 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=21 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=64144 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=21 max=100 examined=7 claimed=7 next=28
// [INFO] pay order=22 owner=u21 paid=862 claimedAmount=1729 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=22 logs=[1-3]
// [INFO] pay order=23 owner=u22 paid=898 claimedAmount=1802 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=23 logs=[1-3]
// [INFO] pay order=24 owner=u23 paid=935 claimedAmount=1875 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=24 logs=[1-3]
// [INFO] pay order=25 owner=u24 paid=971 claimedAmount=1948 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=25 logs=[1-3]
// [INFO] pay order=26 owner=u25 paid=1007 claimedAmount=2020 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=26 logs=[1-3]
// [INFO] pay order=27 owner=u26 paid=1044 claimedAmount=2094 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=27 logs=[1-3]
// [INFO] pay order=28 owner=u27 paid=1080 claimedAmount=2166 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=28 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=57347 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=28 max=100 examined=7 claimed=7 next=35
// [INFO] pay order=29 owner=u28 paid=1116 claimedAmount=2239 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=29 logs=[1-3]
// [INFO] pay order=30 owner=u29 paid=1153 claimedAmount=2313 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=30 logs=[1-3]
// [INFO] pay order=31 owner=u30 paid=1189 claimedAmount=2385 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=31 logs=[1-3]
// [INFO] pay order=32 owner=u31 paid=1226 claimedAmount=2459 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=32 logs=[1-3]
// [INFO] pay order=33 owner=u32 paid=1262 claimedAmount=2531 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=33 logs=[1-3]
// [INFO] pay order=34 owner=u33 paid=1298 claimedAmount=2604 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=34 logs=[1-3]
// [INFO] pay order=35 owner=u34 paid=1335 claimedAmount=2678 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=35 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=48768 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=35 max=100 examined=7 claimed=7 next=42
// [INFO] pay order=36 owner=u35 paid=1371 claimedAmount=2750 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=36 logs=[1-3]
// [INFO] pay order=37 owner=u36 paid=1407 claimedAmount=2823 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=37 logs=[1-3]
// [INFO] pay order=38 owner=u37 paid=1444 claimedAmount=2896 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=38 logs=[1-3]
// [INFO] pay order=39 owner=u38 paid=1480 claimedAmount=2969 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=39 logs=[1-3]
// [INFO] pay order=40 owner=u39 paid=1517 claimedAmount=3043 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=40 logs=[1-3]
// [INFO] pay order=41 owner=u40 paid=1553 claimedAmount=3115 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=41 logs=[1-3]
// [INFO] pay order=42 owner=u41 paid=1589 claimedAmount=3188 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=42 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=38407 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=42 max=100 examined=7 claimed=7 next=49
// [INFO] pay order=43 owner=u42 paid=1626 claimedAmount=3261 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=43 logs=[1-3]
// [INFO] pay order=44 owner=u43 paid=1662 claimedAmount=3334 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=44 logs=[1-3]
// [INFO] pay order=45 owner=u44 paid=1698 claimedAmount=3407 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=45 logs=[1-3]
// [INFO] pay order=46 owner=u45 paid=1735 claimedAmount=3480 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=46 logs=[1-3]
// [INFO] pay order=47 owner=u46 paid=1771 claimedAmount=3553 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=47 logs=[1-3]
// [INFO] pay order=48 owner=u47 paid=1808 claimedAmount=3626 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=48 logs=[1-3]
// [INFO] pay order=49 owner=u48 paid=1844 claimedAmount=3699 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=49 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=26263 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=49 max=100 examined=7 claimed=7 next=57
// [INFO] pay order=50 owner=u49 paid=1880 claimedAmount=3772 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=50 logs=[1-3]
// [INFO] pay order=51 owner=u50 paid=1917 claimedAmount=3845 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=51 logs=[1-3]
// [INFO] pay order=52 owner=u51 paid=1953 claimedAmount=3918 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=52 logs=[1-3]
// [INFO] pay order=53 owner=u52 paid=1990 claimedAmount=3991 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=53 logs=[1-3]
// [INFO] pay order=54 owner=u53 paid=2026 claimedAmount=4064 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=54 logs=[1-3]
// [INFO] pay order=56 owner=u55 paid=2099 claimedAmount=4210 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=56 logs=[1-3]
// [INFO] pay order=57 owner=u56 paid=2135 claimedAmount=4283 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=57 logs=[1-3]
// [INFO] escrow FOO=75745 BAR=12263 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=57 max=100 examined=6 claimed=6 next=0
// [INFO] pay order=58 owner=u57 paid=2171 claimedAmount=4355 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=58 logs=[1-3]
// [INFO] pay order=59 owner=u58 paid=2208 claimedAmount=4429 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=59 logs=[1-3]
// [INFO] pay order=60 owner=u59 paid=2244 claimedAmount=4502 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=60 logs=[1-3]
// [INFO] pay order=61 owner=u60 paid=2281 claimedAmount=4575 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=61 logs=[1-3]
// [INFO] pay order=62 owner=u61 paid=2317 claimedAmount=4648 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=62 logs=[1-3]
// [INFO] pay order=63 owner=late paid=982 claimedAmount=982 debtX128=671127139236239478960056884796366147524 status=active
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=75745 BAR=60 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 4. maxOrderCount 5 below the cap: round 3 in 13 pages, originals complete
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=74746 swapOut=73502 routerFee=110 executionFee=73 protocolFee=367 orderOut=73062 next=1234568100
// [INFO] escrow FOO=999 BAR=73122 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=5 examined=5 claimed=5 next=5
// [INFO] pay order=1 owner=u0 paid=97 claimedAmount=293 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=2 owner=u1 paid=133 claimedAmount=402 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=3 owner=u2 paid=170 claimedAmount=513 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=4 owner=u3 paid=206 claimedAmount=621 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=5 owner=u4 paid=242 claimedAmount=730 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=72274 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=5 max=5 examined=5 claimed=5 next=11
// [INFO] pay order=6 owner=u5 paid=278 claimedAmount=839 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=8 owner=u7 paid=350 claimedAmount=1057 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=9 owner=u8 paid=387 claimedAmount=1167 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=10 owner=u9 paid=423 claimedAmount=1276 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=11 owner=u10 paid=459 claimedAmount=1385 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=70377 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=11 max=5 examined=5 claimed=5 next=16
// [INFO] pay order=12 owner=u11 paid=495 claimedAmount=1494 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=13 owner=u12 paid=531 claimedAmount=1603 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=14 owner=u13 paid=567 claimedAmount=1712 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=15 owner=u14 paid=604 claimedAmount=1822 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=16 owner=u15 paid=640 claimedAmount=1930 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=67540 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=16 max=5 examined=5 claimed=5 next=21
// [INFO] pay order=17 owner=u16 paid=676 claimedAmount=2040 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=18 owner=u17 paid=712 claimedAmount=2149 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=19 owner=u18 paid=748 claimedAmount=2258 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=20 owner=u19 paid=784 claimedAmount=2367 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=21 owner=u20 paid=821 claimedAmount=2476 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=63799 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=21 max=5 examined=5 claimed=5 next=26
// [INFO] pay order=22 owner=u21 paid=857 claimedAmount=2586 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=23 owner=u22 paid=893 claimedAmount=2695 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=24 owner=u23 paid=929 claimedAmount=2804 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=25 owner=u24 paid=965 claimedAmount=2913 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=26 owner=u25 paid=1001 claimedAmount=3021 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=59154 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=26 max=5 examined=5 claimed=5 next=31
// [INFO] pay order=27 owner=u26 paid=1038 claimedAmount=3132 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=28 owner=u27 paid=1074 claimedAmount=3240 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=29 owner=u28 paid=1110 claimedAmount=3349 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=30 owner=u29 paid=1146 claimedAmount=3459 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=31 owner=u30 paid=1182 claimedAmount=3567 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=53604 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=31 max=5 examined=5 claimed=5 next=36
// [INFO] pay order=32 owner=u31 paid=1218 claimedAmount=3677 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=33 owner=u32 paid=1255 claimedAmount=3786 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=34 owner=u33 paid=1291 claimedAmount=3895 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=35 owner=u34 paid=1327 claimedAmount=4005 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=36 owner=u35 paid=1363 claimedAmount=4113 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=47150 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=36 max=5 examined=5 claimed=5 next=41
// [INFO] pay order=37 owner=u36 paid=1399 claimedAmount=4222 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=38 owner=u37 paid=1435 claimedAmount=4331 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=39 owner=u38 paid=1472 claimedAmount=4441 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=40 owner=u39 paid=1508 claimedAmount=4551 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=41 owner=u40 paid=1544 claimedAmount=4659 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=39792 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=41 max=5 examined=5 claimed=5 next=46
// [INFO] pay order=42 owner=u41 paid=1580 claimedAmount=4768 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=43 owner=u42 paid=1616 claimedAmount=4877 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=44 owner=u43 paid=1652 claimedAmount=4986 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=45 owner=u44 paid=1689 claimedAmount=5096 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=46 owner=u45 paid=1725 claimedAmount=5205 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=31530 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=46 max=5 examined=5 claimed=5 next=51
// [INFO] pay order=47 owner=u46 paid=1761 claimedAmount=5314 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=48 owner=u47 paid=1797 claimedAmount=5423 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=49 owner=u48 paid=1833 claimedAmount=5532 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=50 owner=u49 paid=1869 claimedAmount=5641 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=51 owner=u50 paid=1906 claimedAmount=5751 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=22364 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=51 max=5 examined=5 claimed=5 next=57
// [INFO] pay order=52 owner=u51 paid=1942 claimedAmount=5860 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=53 owner=u52 paid=1978 claimedAmount=5969 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=54 owner=u53 paid=2014 claimedAmount=6078 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=56 owner=u55 paid=2086 claimedAmount=6296 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=57 owner=u56 paid=2123 claimedAmount=6406 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=12221 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=57 max=5 examined=5 claimed=5 next=62
// [INFO] pay order=58 owner=u57 paid=2159 claimedAmount=6514 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=59 owner=u58 paid=2195 claimedAmount=6624 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=60 owner=u59 paid=2231 claimedAmount=6733 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=61 owner=u60 paid=2267 claimedAmount=6842 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] pay order=62 owner=u61 paid=2303 claimedAmount=6951 debtX128=1003743069078339471167814832622067175878 status=completed
// [INFO] escrow FOO=999 BAR=1066 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=62 max=5 examined=1 claimed=1 next=0
// [INFO] pay order=63 owner=late paid=976 claimedAmount=1958 debtX128=1003743069078339471167814832622067175878 status=active
// [INFO] log order=63 logs=[2-4]
// [INFO] escrow FOO=999 BAR=90 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 5. The late order finishes; one page completes it
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=999 swapOut=979 routerFee=1 executionFee=0 protocolFee=4 orderOut=975 next=1234568160
// [INFO] escrow FOO=0 BAR=1065 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=5 examined=1 claimed=1 next=0
// [INFO] pay order=63 owner=late paid=974 claimedAmount=2932 debtX128=1335850484241417551124561821857276391262 status=completed
// [INFO] escrow FOO=0 BAR=91 pendingProtocolFee=FOO:0,BAR:0
// [INFO] total out 223178 paid 223087 dust 91 orders 63
// [SCENARIO] done
