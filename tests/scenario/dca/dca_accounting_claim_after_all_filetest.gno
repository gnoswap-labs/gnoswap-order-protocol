// PKGPATH: gno.land/r/demo/main

// DCA order - rounds run without any claim; afterwards a single
// ClaimGroupOrders pass (and, for an hourly group, one Claim per order by a
// third party) pays everything accrued exactly, completes and deletes every
// order, and releases every execution log. An order joining the idle group
// while ended orders are still unclaimed does not share their rounds.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 40)
	h.SetProtocolFeeRate(0, cur, 75)

	println("[SCENARIO] 1. Eight orders (two join late) run every round, nobody claims")

	orders := []*h.Order{}
	for i := 0; i < 6; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(800+i*997), int64(2+i%4)))
	}

	g := h.ModelGroup(groupID)
	for g.OrderAmount() > 0 {
		if g.Round == 2 {
			for i := 6; i < 8; i++ {
				testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
				orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(2100+i), 3))
			}
		}

		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)
	}

	h.Eq(uint64(5), g.Round)

	for _, o := range orders {
		h.Eq(int64(0), h.BalanceOf(h.BarPath, o.Owner))
		h.Eq(int64(o.End-o.Start+2)/3, h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount()) // one log per 3 rounds, none released
		println("[INFO] order", o.ID, "rounds", o.Start+1, "-", o.End, "claimable", dca.GetClaimableAmount(o.ID))
	}

	println("[SCENARIO] 2. A joiner restarts the idle group while ended orders are unclaimed")

	frozen := map[uint64]int64{}
	for _, o := range orders {
		frozen[o.ID] = dca.GetClaimableAmount(o.ID)
	}

	testing.SetRealm(h.User("joiner"))
	joiner := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 4321, 1)
	h.Eq(uint64(5), joiner.Start)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	in6, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(4321), in6)

	for _, o := range orders {
		h.Eq(frozen[o.ID], dca.GetClaimableAmount(o.ID)) // ended orders do not share round 6
	}

	orders = append(orders, joiner)

	println("[SCENARIO] 3. One ClaimGroupOrders page pays every order exactly")

	count, cursor := h.ClaimGroup(0, cur, groupID, 0, 50)
	h.Eq(len(orders), count)
	h.Eq(uint64(0), cursor)

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Ok(dust <= int64(len(orders)), "one final claim leaves at most one unit per order")
	println("[INFO] group 60 out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust)

	println("[SCENARIO] 4. Hourly group: four rounds without claims, then one Claim per order by a third party")

	hourID := h.FooBar(h.Hour)
	hourOrders := []*h.Order{}

	for i := 0; i < 3; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("hour%d", i)))
		hourOrders = append(hourOrders, h.Create(0, cur, h.FooPath, h.BarPath, h.Hour, 0, int64(5000+i*1111), int64(2+i)))
	}

	hg := h.ModelGroup(hourID)
	testing.SetRealm(h.KeeperRealm)

	for hg.OrderAmount() > 0 {
		h.SkipToNext(hourID)
		h.Execute(0, cur, hourID)
	}

	h.Eq(uint64(4), hg.Round)

	var anyone runtime.Realm = h.User("anyone")

	paidBefore := h.TotalPaid(h.BarPath)

	for _, o := range hourOrders {
		testing.SetRealm(anyone)
		h.Claim(0, cur, o) // anyone may claim; the output goes to the owner
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		h.Eq(int64(0), h.BalanceOf(h.BarPath, anyone.Address()))
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
	}

	h.Ok(hg.TotalOut-(h.TotalPaid(h.BarPath)-paidBefore) <= int64(len(hourOrders)), "hourly dust bounded")
	println("[INFO] group 3600 out", hg.TotalOut, "paid", h.TotalPaid(h.BarPath)-paidBefore)

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Eight orders (two join late) run every round, nobody claims
// [INFO] order 1 rounds 1 - 2 claimable 1576
// [INFO] order 2 rounds 1 - 3 claimable 5306
// [INFO] order 3 rounds 1 - 4 claimable 10992
// [INFO] order 4 rounds 1 - 5 claimable 18634
// [INFO] order 5 rounds 1 - 2 claimable 9433
// [INFO] order 6 rounds 1 - 3 claimable 17082
// [INFO] order 7 rounds 3 - 5 claimable 6202
// [INFO] order 8 rounds 3 - 5 claimable 6205
// [SCENARIO] 2. A joiner restarts the idle group while ended orders are unclaimed
// [SCENARIO] 3. One ClaimGroupOrders page pays every order exactly
// [INFO] group 60 out 79670 paid 79665 dust 5
// [SCENARIO] 4. Hourly group: four rounds without claims, then one Claim per order by a third party
// [INFO] group 3600 out 55968 paid 55967
// [SCENARIO] done
