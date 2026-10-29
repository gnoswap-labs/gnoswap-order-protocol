// PKGPATH: gno.land/r/demo/main

// DCA order - RemoveAllowedInterval: the existing 60s group keeps executing
// and paying (claims, cancels, keeper pages) with exact amounts, while new
// 60s orders are rejected with [GNOSWAP-ORDER-DCA-003] and nothing is
// escrowed. Removing an interval that is not allowed, or the last allowed
// one, is rejected.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob, carol, dave          = h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave")
	aliceOrder, bobOrder, carolOrder *h.Order
)

func main(cur realm) {
	setup(cur)
	createOrdersAndRunRound(cur)
	removeMinuteInterval(cur)
	keepRunningExistingGroup(cur)
	rejectOrderInIdleGroup(cur)
	keepLastAllowedInterval(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)
	println()
}

func createOrdersAndRunRound(cur realm) {
	println("[SCENARIO] 1. Three 60s orders, round 1 runs")

	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 4)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3000, 3)

	testing.SetRealm(carol)

	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 4)

	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	println()
}

func removeMinuteInterval(cur realm) {
	println("[SCENARIO] 2. Admin removes 60s; new 60s orders are rejected")
	testing.SetRealm(alice)
	h.Aborts("unauthorized", func() { dca.RemoveAllowedInterval(cross(cur), h.Minute) })
	testing.SetRealm(h.AdminRealm)
	dca.RemoveAllowedInterval(cross(cur), h.Minute)
	h.Ok(!h.Config().IsAllowedInterval(h.Minute), "removed")
	h.Info("RemoveAllowedInterval 60s by admin")
	h.Detail("allowed", "intervals "+h.JoinInt64s(h.Config().AllowedIntervals()))
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.RemoveAllowedInterval(cross(cur), h.Minute) })

	testing.SetRealm(dave)
	h.Fund(0, cur, h.FooPath, 5000)
	h.Aborts("[GNOSWAP-ORDER-DCA-003] invalid interval || interval(60)", func() {
		dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 5)
	})
	h.Eq(int64(5000), h.BalanceOf(h.FooPath, dave.Address()))
	h.CheckAll()
	h.Info(ufmt.Sprintf("dave keeps all %d FOO: nothing was escrowed", h.BalanceOf(h.FooPath, dave.Address())))
	println()
}

func keepRunningExistingGroup(cur realm) {
	println("[SCENARIO] 3. The existing group keeps running and paying")

	g := h.ModelGroup(groupID)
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
		h.Info(ufmt.Sprintf("Order #%d settled: paid %d BAR, refunded %d FOO (pro-rata floor %d BAR)", o.ID, o.Paid, o.Refunded, o.FloorSum))
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	println()
}

func rejectOrderInIdleGroup(cur realm) {
	println("[SCENARIO] 4. The idle group cannot be revived by a new 60s order")
	testing.SetRealm(dave)
	h.Aborts("[GNOSWAP-ORDER-DCA-003]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 5) })
	println()
}

func keepLastAllowedInterval(cur realm) {
	println("[SCENARIO] 5. The last allowed interval cannot be removed")
	testing.SetRealm(h.AdminRealm)

	for _, interval := range []int64{h.Hour, h.Day, 7 * h.Day} {
		dca.RemoveAllowedInterval(cross(cur), interval)
		h.Info(ufmt.Sprintf("RemoveAllowedInterval %ds by admin", interval))
		h.Detail("allowed", "intervals "+h.JoinInt64s(h.Config().AllowedIntervals()))
	}

	h.Aborts("[GNOSWAP-ORDER-DCA-012]", func() { dca.RemoveAllowedInterval(cross(cur), 30*h.Day) })
	h.Eq("[2592000]", h.JoinInt64s(h.Config().AllowedIntervals()))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
//
// [SCENARIO] 1. Three 60s orders, round 1 runs
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 4000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 9000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 13000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 4 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-4, deposit 2000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 15000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4500, amountOutMin 4490
//     round   : 1, sold 4500 FOO, swap out 4490 BAR, router fee 6 BAR, execution fee 44 BAR
//     orders  : receive 4446 BAR, next round at 1234567980
//     escrow  : 10500 FOO, 4446 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Admin removes 60s; new 60s orders are rejected
// [EXPECT] reverted with "unauthorized"
// [INFO] RemoveAllowedInterval 60s by admin
//     allowed : intervals [3600 86400 604800 2592000]
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003] invalid interval || interval(60)"
// [INFO] dave keeps all 5000 FOO: nothing was escrowed
//
// [SCENARIO] 3. The existing group keeps running and paying
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4500, amountOutMin 4488
//     round   : 2, sold 4500 FOO, swap out 4488 BAR, router fee 6 BAR, execution fee 44 BAR
//     orders  : receive 4444 BAR, next round at 1234568040
//     escrow  : 6000 FOO, 8890 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 1975 BAR to alice, 1975 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 6000 FOO, 6915 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #3 by carol
//     refund  : 1000 FOO
//     paid    : 987 BAR to carol, 987 BAR claimed in total, completed
//     escrow  : 5000 FOO, 5928 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3989
//     round   : 3, sold 4000 FOO, swap out 3989 BAR, router fee 5 BAR, execution fee 39 BAR
//     orders  : receive 3950 BAR, next round at 1234568100
//     escrow  : 1000 FOO, 9878 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 987 BAR to alice, 2962 BAR claimed in total, active, logs rounds 4
//     order #2: 8889 BAR to bob, 8889 BAR claimed in total, completed
//     escrow  : 1000 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 996
//     round   : 4, sold 1000 FOO, swap out 996 BAR, router fee 1 BAR, execution fee 9 BAR
//     orders  : receive 987 BAR, next round at 1234568160
//     escrow  : 0 FOO, 989 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 986 BAR to alice, 3948 BAR claimed in total, completed
//     escrow  : 0 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #1 settled: paid 3948 BAR, refunded 0 FOO (pro-rata floor 3949 BAR)
// [INFO] Order #2 settled: paid 8889 BAR, refunded 0 FOO (pro-rata floor 8888 BAR)
// [INFO] Order #3 settled: paid 987 BAR, refunded 1000 FOO (pro-rata floor 987 BAR)
//
// [SCENARIO] 4. The idle group cannot be revived by a new 60s order
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
//
// [SCENARIO] 5. The last allowed interval cannot be removed
// [INFO] RemoveAllowedInterval 3600s by admin
//     allowed : intervals [86400 604800 2592000]
// [INFO] RemoveAllowedInterval 86400s by admin
//     allowed : intervals [604800 2592000]
// [INFO] RemoveAllowedInterval 604800s by admin
//     allowed : intervals [2592000]
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-012]"
//
// [SCENARIO] done
