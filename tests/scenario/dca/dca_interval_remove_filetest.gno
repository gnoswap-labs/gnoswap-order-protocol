// PKGPATH: gno.land/r/demo/main

// DCA order - RemoveAllowedInterval: the existing 60s group keeps executing
// and paying (claims, cancels, keeper pages) with exact amounts, while new
// 60s orders are rejected with [GNOSWAP-ORDER-DCA-003] and nothing is
// escrowed. Removing an interval that is not allowed, or the last allowed
// one, is rejected.

package main

import (
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 30)
	h.SetProtocolFeeRate(0, cur, 100)

	println("[SCENARIO] 1. Three 60s orders, round 1 runs")

	alice, bob, carol, dave := h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 4)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3000, 3)

	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 4)

	g := h.ModelGroup(groupID)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	println("[SCENARIO] 2. Admin removes 60s; new 60s orders are rejected")
	testing.SetRealm(alice)
	h.Aborts("unauthorized", func() { dca.RemoveAllowedInterval(cross(cur), h.Minute) })
	testing.SetRealm(h.AdminRealm)
	dca.RemoveAllowedInterval(cross(cur), h.Minute)
	h.Ok(!h.Config().IsAllowedInterval(h.Minute), "removed")
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.RemoveAllowedInterval(cross(cur), h.Minute) })

	testing.SetRealm(dave)
	h.Fund(0, cur, h.FooPath, 5000)
	h.Aborts("[GNOSWAP-ORDER-DCA-003] invalid interval || interval(60)", func() {
		dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 5)
	})
	h.Eq(int64(5000), h.BalanceOf(h.FooPath, dave.Address()))
	h.CheckAll()

	println("[SCENARIO] 3. The existing group keeps running and paying")
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob completed through the keeper page")
	h.SkipToNext(groupID)
	in, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(1000), in)
	h.Eq(int64(0), g.OrderAmount())
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)

	for _, o := range []*h.Order{aliceOrder, bobOrder, carolOrder} {
		h.Ok(!h.OrderExists(o.ID), "settled")
		println("[INFO] order", o.ID, "paid", o.Paid, "refund", o.Refunded, "pro-rata floor", o.FloorSum)
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	println("[SCENARIO] 4. The idle group cannot be revived by a new 60s order")
	testing.SetRealm(dave)
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 5) })

	println("[SCENARIO] 5. The last allowed interval cannot be removed")
	testing.SetRealm(h.AdminRealm)

	for _, interval := range []int64{h.Hour, h.Day, 7 * h.Day} {
		dca.RemoveAllowedInterval(cross(cur), interval)
	}

	h.Aborts("[GNOSWAP-ORDER-DCA-012]", func() { dca.RemoveAllowedInterval(cross(cur), 30*h.Day) })
	h.Eq("[2592000]", h.JoinInt64s(h.Config().AllowedIntervals()))

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Three 60s orders, round 1 runs
// [SCENARIO] 2. Admin removes 60s; new 60s orders are rejected
// [SCENARIO] 3. The existing group keeps running and paying
// [INFO] order 1 paid 3936 refund 0 pro-rata floor 3937
// [INFO] order 2 paid 8862 refund 0 pro-rata floor 8862
// [INFO] order 3 paid 984 refund 1000 pro-rata floor 984
// [SCENARIO] 4. The idle group cannot be revived by a new 60s order
// [SCENARIO] 5. The last allowed interval cannot be removed
// [SCENARIO] done
