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
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=30
// [INFO] config protocolFeeRate=100
// [SCENARIO] 1. Three 60s orders, round 1 runs
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-4 deposit=4000 next=1234567920
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=4000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=3000 rounds=1-3 deposit=9000 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=13000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=carol group=FOO>BAR:60:0 amountPerExecution=500 rounds=1-4 deposit=2000 next=1234567920
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=15000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=4500 swapOut=4490 routerFee=6 executionFee=13 protocolFee=44 orderOut=4433 next=1234567980
// [INFO] escrow FOO=10500 BAR=4433 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. Admin removes 60s; new 60s orders are rejected
// [EXPECT] abort contains="unauthorized"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003] invalid interval || interval(60)"
// [SCENARIO] 3. The existing group keeps running and paying
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=4500 swapOut=4488 routerFee=6 executionFee=13 protocolFee=44 orderOut=4431 next=1234568040
// [INFO] escrow FOO=6000 BAR=8864 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=1969 claimedAmount=1969 debtX128=670280644530488564475411671172265205853 status=active
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=6000 BAR=6895 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=3 owner=carol refund=1000 paid=984 claimedAmount=984
// [INFO] escrow FOO=5000 BAR=5911 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=4000 swapOut=3989 routerFee=5 executionFee=11 protocolFee=39 orderOut=3939 next=1234568100
// [INFO] escrow FOO=1000 BAR=9850 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=10 examined=2 claimed=2 next=0
// [INFO] pay order=1 owner=alice paid=984 claimedAmount=2953 debtX128=1005373705355882716370969815840698952084 status=active
// [INFO] log order=1 logs=[4]
// [INFO] pay order=2 owner=bob paid=8863 claimedAmount=8863 debtX128=1005373705355882716370969815840698952084 status=completed
// [INFO] escrow FOO=1000 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1000 swapOut=996 routerFee=1 executionFee=2 protocolFee=9 orderOut=985 next=1234568160
// [INFO] escrow FOO=0 BAR=988 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=984 claimedAmount=3937 debtX128=1340551836773007102882393804160990640368 status=completed
// [INFO] escrow FOO=0 BAR=4 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 paid 3937 refund 0 pro-rata floor 3938
// [INFO] order 2 paid 8863 refund 0 pro-rata floor 8863
// [INFO] order 3 paid 984 refund 1000 pro-rata floor 984
// [SCENARIO] 4. The idle group cannot be revived by a new 60s order
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [SCENARIO] 5. The last allowed interval cannot be removed
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [SCENARIO] done
