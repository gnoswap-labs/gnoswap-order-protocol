// PKGPATH: gno.land/r/demo/main

// DCA order - implementation upgrade. A test-only v1 implementation
// (gno.land/r/gnoswap/order/dca/impl/v1, a full copy of impl/v0 like
// GnoSwap's implements/v2_valid fixtures) registers with the proxy. Only
// admin can switch to it, and an unknown path is rejected. UpgradeImpl runs
// v1's registered initializer exactly once (InitializeCount); after the
// switch every stored item (orders, execution logs, groups, pending
// execution fees, config, indexes) reads back unchanged, and orders can be
// created, executed, claimed, and cancelled with exact amounts; switching
// back to v0 works the same way and does not rerun v1's initializer.
// v1 also releases the execution logs of orders created under v0.
// UpgradeImpl during a round (ErrUpgradeWhileExecuting) is covered by the proxy unit tests
// (contracts/r/gnoswap/order/dca/upgrade_test.gno).

package main

import (
	"chain/runtime"
	"strings"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	implv1 "gno.land/r/gnoswap/order/dca/impl/v1"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const (
	v0Path = "gno.land/r/gnoswap/order/dca/impl/v0"
	v1Path = "gno.land/r/gnoswap/order/dca/impl/v1"
)

var (
	minuteID = h.FooBar(h.Minute)
	twoMinID = h.FooBar(120)

	alice, bob, carol, dave          runtime.Realm
	aliceOrder, bobOrder, carolOrder *h.Order
	daveOrder                        *h.Order
	before                           string
	initCount                        int
)

func main(cur realm) {
	setup(cur)
	buildStateUnderV0(cur)
	rejectUnauthorizedUpgrades(cur)
	upgradeToV1(cur)
	runOrdersUnderV1(cur)
	rollBackToV0(cur)
	releaseAcrossVersions(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.Eq(v0Path, dca.GetImplementationPackagePath())

	initCount = implv1.InitializeCount()

	h.Info("GetImplementationPackagePath: " + dca.GetImplementationPackagePath())
	h.Detail("v1 init", ufmt.Sprintf("registered, initializer runs: %d", implv1.InitializeCount()))
	println()
}

func buildStateUnderV0(cur realm) {
	println("[SCENARIO] 1. Build state under v0: config, two groups, logs, pending fees")
	h.SetExecutionFeeRate(0, cur, 100)
	h.SetMinExecutionGapRate(0, cur, 4000)
	h.SetMaxClaimBatchSize(0, cur, 20)
	dca.AddAllowedInterval(cross(cur), 120)
	h.Info("AddAllowedInterval 120s by admin")
	dca.SetOrderLimits(cross(cur), 5, 500)
	h.Info("SetOrderLimits by admin")
	h.Detail("input", "minAmountPerExecution 5, maxExecutionCount 500")
	dca.SetSlotStep(cross(cur), h.Day, 6*h.Hour)
	h.Info("SetSlotStep by admin")
	h.Detail("input", "interval 86400s, step 21600s")

	alice, bob, carol, dave = h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave")
	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 4)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2500, 3)

	testing.SetRealm(carol)

	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, 120, 0, 700, 3)

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID)
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder) // releases alice's round-1 log

	// GnoSwap protocol fee halt: the next round cannot forward alice's claim fee,
	// so it stays pending in DCA.
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(minuteID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, minuteID)
	h.Ok(dca.GetPendingExecutionFeeAmount(h.BarPath) > 0, "pending execution fee")

	before = snapshot()
	h.Ok(!strings.Contains(before, "%!"), before)
	h.Info(ufmt.Sprintf("Pending execution fee: %d BAR", h.PendingExecutionFee(h.BarPath)))
	println()
}

func rejectUnauthorizedUpgrades(cur realm) {
	println("[SCENARIO] 2. Only admin upgrades; unknown paths are rejected")
	testing.SetRealm(alice)
	h.Info("UpgradeImpl to impl/v1 by alice (not admin)")
	h.Aborts("unauthorized", func() { dca.UpgradeImpl(cross(cur), v1Path) })
	testing.SetRealm(h.AdminRealm)
	h.Info("UpgradeImpl to impl/v9 by admin (not registered)")
	h.Aborts("initializer not found", func() { dca.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/dca/impl/v9") })
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Eq(initCount, implv1.InitializeCount()) // a rejected upgrade runs no initializer
	h.Eq(before, snapshot())
	h.Info("Implementation stays " + dca.GetImplementationPackagePath() + "; stored data unchanged")
	println()
}

func upgradeToV1(cur realm) {
	println("[SCENARIO] 3. Admin upgrades to v1: its initializer runs once, all stored data reads back unchanged")

	from := dca.GetImplementationPackagePath()
	dca.UpgradeImpl(cross(cur), v1Path)
	h.Eq(v1Path, dca.GetImplementationPackagePath())
	h.Eq(initCount+1, implv1.InitializeCount())
	initCount = implv1.InitializeCount()

	h.Eq(before, snapshot())
	h.CheckAll()
	h.Info("UpgradeImpl by admin")
	h.Detail("input", v1Path)
	h.Detail("result", "implementation "+from+" -> "+dca.GetImplementationPackagePath()+", stored data unchanged")
	h.Detail("v1 init", ufmt.Sprintf("initializer runs: %d", initCount))
	println()
}

func runOrdersUnderV1(cur realm) {
	println("[SCENARIO] 4. Under v1: rounds of v0 orders, a new order settled under v1, config changes, fees all exact")
	h.SetProtocolFeeHalted(0, cur, false)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // forwards the pending execution fee too; bob's last round
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)

	testing.SetRealm(dave)

	daveOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 333, 2)
	h.Eq(uint64(4), daveOrder.ID) // the order ID sequence continues

	testing.SetRealm(h.AdminRealm)
	h.SetMaxClaimBatchSize(0, cur, 30)
	h.SetExecutionFeeRate(0, cur, 250)

	testing.SetRealm(h.KeeperRealm)

	for daveOrder.Active && !daveOrder.Ended() {
		h.SkipToNext(minuteID)
		h.Execute(0, cur, minuteID)
	}

	// dave's order was created under v1, so v1 releases its logs and deletes it.
	testing.SetRealm(dave)
	h.Claim(0, cur, daveOrder)
	h.Ok(!h.OrderExists(daveOrder.ID), "dave completed under v1")
	h.Eq(v1Path, dca.GetImplementationPackagePath())
	h.Eq(initCount, implv1.InitializeCount()) // calls do not rerun the initializer
	println()
}

func rollBackToV0(cur realm) {
	println("[SCENARIO] 5. Roll back to v0: data unchanged, v0 orders settle with exact amounts")
	testing.SetRealm(h.AdminRealm)

	mid := snapshot()
	from := dca.GetImplementationPackagePath()

	dca.UpgradeImpl(cross(cur), v0Path)
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Eq(initCount, implv1.InitializeCount()) // only v0's initializer runs
	h.Eq(mid, snapshot())
	h.Info("UpgradeImpl by admin")
	h.Detail("input", v0Path)
	h.Detail("result", "implementation "+from+" -> "+dca.GetImplementationPackagePath()+", stored data unchanged")
	h.Detail("v1 init", ufmt.Sprintf("initializer runs: %d (unchanged)", initCount))

	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob completed under v0")
	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder)

	g := h.ModelGroup(minuteID)
	testing.SetRealm(h.KeeperRealm)

	for g.OrderAmount() > 0 {
		h.SkipToNext(minuteID)
		h.Execute(0, cur, minuteID)
	}

	h.ClaimGroupAll(0, cur, minuteID, 0, 10)

	for _, o := range h.Orders() {
		h.Ok(!h.OrderExists(o.ID), "all orders settled")
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Info(ufmt.Sprintf("Total: owners were paid %d BAR, %d BAR dust stays in escrow", h.TotalPaid(h.BarPath), h.Escrow(h.BarPath)))
	println()
}

// releaseAcrossVersions settles, under v1, orders created under v0: a claim
// that releases the order's last log (completing and deleting it), and a
// claim that releases a full log followed by a cancel.
func releaseAcrossVersions(cur realm) {
	println("[SCENARIO] 6. v1 releases the logs of orders created under v0")
	testing.SetRealm(dave)

	daveOnV0 := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 1)

	testing.SetRealm(bob)

	bobOnV0 := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 400, 4)

	testing.SetRealm(h.AdminRealm)
	dca.UpgradeImpl(cross(cur), v1Path) // back to a previously active path
	h.Eq(v1Path, dca.GetImplementationPackagePath())
	h.Eq(initCount+1, implv1.InitializeCount())
	initCount = implv1.InitializeCount()

	h.Info("UpgradeImpl by admin")
	h.Detail("input", v1Path)
	h.Detail("v1 init", ufmt.Sprintf("initializer runs: %d", initCount))

	testing.SetRealm(h.KeeperRealm)

	for i := 0; i < 3; i++ {
		h.SkipToNext(minuteID)
		h.Execute(0, cur, minuteID)
	}

	testing.SetRealm(dave)
	h.Claim(0, cur, daveOnV0)
	h.Ok(!h.OrderExists(daveOnV0.ID), "dave completed and deleted on v1")

	testing.SetRealm(bob)
	h.Claim(0, cur, bobOnV0)
	h.Eq(int64(1), h.MustOrder(dca.GetOrder(bobOnV0.ID)).ExecutionLogCount()) // rounds 1-3 released, round 4 left

	refund, _ := h.Cancel(0, cur, bobOnV0)
	h.Eq(int64(400), refund)
	h.Ok(!h.OrderExists(bobOnV0.ID), "bob cancelled and deleted on v1")
	h.Eq(int64(0), h.Escrow(h.FooPath))
	println()
}

// snapshot serializes everything the getters expose.
func snapshot() string {
	config := h.Config()
	s := ufmt.Sprintf("config %d %d %d %d %d %s slotStep(day) %d\n", config.ExecutionFeeRate(),
		config.MinAmountPerExecution(), config.MaxExecutionCount(),
		config.MinExecutionGapRate(), config.MaxClaimBatchSize(), h.JoinInt64s(config.AllowedIntervals()), config.SlotStep(h.Day))
	s += ufmt.Sprintf("pending execution fee %d\n", dca.GetPendingExecutionFeeAmount(h.BarPath))
	s += "groups " + h.GroupIDs(100) + "\n"
	s += "due " + h.DueIDs(dca.GetExecutableGroups("", 100)) + "\n"

	for _, gid := range strings.Split(h.GroupIDs(100), ",") {
		group := h.MustGroup(dca.GetGroup(gid))
		s += ufmt.Sprintf("group %s round %d amount %d acc %s next %d active %d marks %d slot %d\n", gid, group.Round(),
			group.OrderAmount(), group.AccumulatedOutputPerAmountX128().ToString(), group.NextExecutionTimestamp(),
			group.ActiveOrderCount(), dca.GetGroupRoundMarks(gid).Size(), group.SlotOffset())

		for _, id := range dca.GetOrderIDsByGroup(gid, 0, 100) {
			o := h.MustOrder(dca.GetOrder(id))

			ownerIDs := dca.GetOrderIDsByOwner(o.Owner(), 0, 100)
			s += ufmt.Sprintf("  order %d %s %d %d %d %s %s %d %d logs %d claimable %d owner orders %s\n", id, o.Owner().String(),
				o.AmountPerExecution(), o.StartRound(), o.EndRound(), o.DebtX128().ToString(), o.ClaimedAmount().ToString(),
				o.CreatedTimestamp(), o.CreatedHeight(), o.ExecutionLogCount(), dca.GetClaimableAmount(id), h.JoinUint64s(ownerIDs))

			for _, l := range h.ExecutionLogs(id) {
				s += ufmt.Sprintf("    log %d-%d %d\n", l.FirstRound(), l.LastRound(), l.AmountIn())
			}
		}
	}

	return s
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] GetImplementationPackagePath: gno.land/r/gnoswap/order/dca/impl/v0
//     v1 init : registered, initializer runs: 0
//
// [SCENARIO] 1. Build state under v0: config, two groups, logs, pending fees
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] SetMinExecutionGapRate 4000 bps
// [INFO] SetMaxClaimBatchSize 20
// [INFO] AddAllowedInterval 120s by admin
// [INFO] SetOrderLimits by admin
//     input   : minAmountPerExecution 5, maxExecutionCount 500
// [INFO] SetSlotStep by admin
//     input   : interval 86400s, step 21600s
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds, execution fee 100 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 4000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 7500 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 11500 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 120s, slot offset 0, 700 FOO per round, 3 rounds, execution fee 100 bps
//     order   : #3 in FOO>BAR:120:0, rounds 1-3, deposit 2100 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 13600 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3497
//     round   : 1, sold 3500 FOO, swap out 3497 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3497 BAR before their execution fees, next round at 1234567980
//     escrow  : 10100 FOO, 3497 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 698
//     round   : 1, sold 700 FOO, swap out 698 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 698 BAR before their execution fees, next round at 1234568040
//     escrow  : 9400 FOO, 4195 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 990 BAR to alice, 990 BAR claimed in total, execution fee 9 BAR at 100 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 9400 FOO, 3205 BAR, pending execution fee 0 FOO / 9 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3496
//     round   : 2, sold 3500 FOO, swap out 3496 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3496 BAR before their execution fees, next round at 1234568040
//     escrow  : 5900 FOO, 6701 BAR, pending execution fee 0 FOO / 9 BAR
// [INFO] Pending execution fee: 9 BAR
//
// [SCENARIO] 2. Only admin upgrades; unknown paths are rejected
// [INFO] UpgradeImpl to impl/v1 by alice (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] UpgradeImpl to impl/v9 by admin (not registered)
// [EXPECT] reverted with "initializer not found"
// [INFO] Implementation stays gno.land/r/gnoswap/order/dca/impl/v0; stored data unchanged
//
// [SCENARIO] 3. Admin upgrades to v1: its initializer runs once, all stored data reads back unchanged
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/v1
//     result  : implementation gno.land/r/gnoswap/order/dca/impl/v0 -> gno.land/r/gnoswap/order/dca/impl/v1, stored data unchanged
//     v1 init : initializer runs: 1
//
// [SCENARIO] 4. Under v1: rounds of v0 orders, a new order settled under v1, config changes, fees all exact
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3495
//     round   : 3, sold 3500 FOO, swap out 3495 BAR, max order fee rate 100 bps, pending execution fee forwarded 9 BAR
//     orders  : receive 3495 BAR before their execution fees, next round at 1234568100
//     escrow  : 2400 FOO, 10187 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 698
//     round   : 2, sold 700 FOO, swap out 698 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 698 BAR before their execution fees, next round at 1234568160
//     escrow  : 1700 FOO, 10885 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 333 FOO per round, 2 rounds, execution fee 100 bps
//     order   : #4 in FOO>BAR:60:0, rounds 4-5, deposit 666 FOO, next round at 1234568100
//     logs    : rounds 4-5
//     escrow  : 2366 FOO, 10885 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetMaxClaimBatchSize 30
// [INFO] SetExecutionFeeRate 250 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1333, amountOutMin 1330
//     round   : 4, sold 1333 FOO, swap out 1330 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1330 BAR before their execution fees, next round at 1234568160
//     escrow  : 1033 FOO, 12215 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 333, amountOutMin 331
//     round   : 5, sold 333 FOO, swap out 331 BAR, max order fee rate 100 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 331 BAR before their execution fees, next round at 1234568220
//     escrow  : 700 FOO, 12546 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #4 by dave
//     paid    : 657 BAR to dave, 657 BAR claimed in total, execution fee 6 BAR at 100 bps, completed
//     escrow  : 700 FOO, 11889 BAR, pending execution fee 0 FOO / 6 BAR
//
// [SCENARIO] 5. Roll back to v0: data unchanged, v0 orders settle with exact amounts
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/v0
//     result  : implementation gno.land/r/gnoswap/order/dca/impl/v1 -> gno.land/r/gnoswap/order/dca/impl/v0, stored data unchanged
//     v1 init : initializer runs: 1 (unchanged)
// [INFO] Claim order #2 by bob
//     paid    : 7417 BAR to bob, 7417 BAR claimed in total, execution fee 74 BAR at 100 bps, completed
//     escrow  : 700 FOO, 4472 BAR, pending execution fee 0 FOO / 80 BAR
// [INFO] CancelOrder order #3 by carol
//     refund  : 700 FOO
//     paid    : 1382 BAR to carol, 1382 BAR claimed in total, execution fee 13 BAR at 100 bps, completed
//     escrow  : 0 FOO, 3090 BAR, pending execution fee 0 FOO / 93 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 1, claimed 1, next cursor 0
//     order #1: 2965 BAR to alice, 3955 BAR claimed in total, execution fee 39 BAR at 100 bps, completed
//     escrow  : 0 FOO, 125 BAR, pending execution fee 0 FOO / 123 BAR
// [INFO] Total: owners were paid 13411 BAR, 125 BAR dust stays in escrow
//
// [SCENARIO] 6. v1 releases the logs of orders created under v0
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 1 rounds, execution fee 250 bps
//     order   : #5 in FOO>BAR:60:0, rounds 6, deposit 500 FOO, next round at 1234568160
//     logs    : rounds 6
//     escrow  : 500 FOO, 125 BAR, pending execution fee 0 FOO / 123 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 400 FOO per round, 4 rounds, execution fee 250 bps
//     order   : #6 in FOO>BAR:60:0, rounds 6-9, deposit 1600 FOO, next round at 1234568160
//     logs    : rounds 6-8, 9
//     escrow  : 2100 FOO, 125 BAR, pending execution fee 0 FOO / 123 BAR
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/v1
//     v1 init : initializer runs: 2
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 900, amountOutMin 898
//     round   : 6, sold 900 FOO, swap out 898 BAR, max order fee rate 250 bps, pending execution fee forwarded 123 BAR
//     orders  : receive 898 BAR before their execution fees, next round at 1234568220
//     escrow  : 1200 FOO, 900 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 400, amountOutMin 398
//     round   : 7, sold 400 FOO, swap out 398 BAR, max order fee rate 250 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 398 BAR before their execution fees, next round at 1234568280
//     escrow  : 800 FOO, 1298 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 400, amountOutMin 398
//     round   : 8, sold 400 FOO, swap out 398 BAR, max order fee rate 250 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 398 BAR before their execution fees, next round at 1234568340
//     escrow  : 400 FOO, 1696 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #5 by dave
//     paid    : 486 BAR to dave, 486 BAR claimed in total, execution fee 12 BAR at 250 bps, completed
//     escrow  : 400 FOO, 1210 BAR, pending execution fee 0 FOO / 12 BAR
// [INFO] Claim order #6 by bob
//     paid    : 1166 BAR to bob, 1166 BAR claimed in total, execution fee 29 BAR at 250 bps, active
//     logs    : rounds 9
//     escrow  : 400 FOO, 44 BAR, pending execution fee 0 FOO / 41 BAR
// [INFO] CancelOrder order #6 by bob
//     refund  : 400 FOO
//     paid    : 0 BAR to bob, 1166 BAR claimed in total, execution fee 29 BAR at 250 bps, completed
//     escrow  : 0 FOO, 44 BAR, pending execution fee 0 FOO / 41 BAR
//
// [SCENARIO] done
