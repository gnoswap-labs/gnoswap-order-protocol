// PKGPATH: gno.land/r/demo/main

// DCA order - implementation upgrade. A test-only implementation
// (gno.land/r/gnoswap/order/dca/impl/testonly, delegating to the v0 logic)
// registers with the proxy. Only admin can switch to it; an unknown path and
// a switch while the execution lock is held are rejected. After the switch
// every stored item (orders, execution logs, groups, pending execution
// fees, config, indexes) reads back unchanged, and orders can be
// created, executed, claimed, and cancelled with exact amounts; switching
// back to v0 works the same way.

package main

import (
	"chain/runtime"
	"strings"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	testonly "gno.land/r/gnoswap/order/dca/impl/testonly"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const (
	v0Path       = "gno.land/r/gnoswap/order/dca/impl/v0"
	testonlyPath = "gno.land/r/gnoswap/order/dca/impl/testonly"
)

var (
	minuteID = h.FooBar(h.Minute)
	twoMinID = h.FooBar(120)

	alice, bob, carol, dave          runtime.Realm
	aliceOrder, bobOrder, carolOrder *h.Order
	daveOrder                        *h.Order
	before                           string
)

func main(cur realm) {
	setup(cur)
	buildStateUnderV0(cur)
	rejectUnauthorizedUpgrades(cur)
	upgradeToTestonly(cur)
	runOrdersUnderTestonly(cur)
	blockCallsWhileLocked(cur)
	rollBackToV0(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Info("GetImplementationPackagePath: " + dca.GetImplementationPackagePath())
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

	// GnoSwap protocol fee halt: the next round's fee stays pending in DCA.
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
	h.Info("UpgradeImpl to impl/testonly by alice (not admin)")
	h.Aborts("unauthorized", func() { dca.UpgradeImpl(cross(cur), testonlyPath) })
	testing.SetRealm(h.AdminRealm)
	h.Info("UpgradeImpl to impl/v9 by admin (not registered)")
	h.Aborts("initializer not found", func() { dca.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/dca/impl/v9") })
	// v0 does not know the test hook value.
	h.Info(ufmt.Sprintf("SetMaxClaimBatchSize %d by admin (the testonly lock hook, invalid under v0)", testonly.LockHook))
	h.Aborts("[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMaxClaimBatchSize(cross(cur), testonly.LockHook) })
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Eq(before, snapshot())
	h.Info("Implementation stays " + dca.GetImplementationPackagePath() + "; stored data unchanged")
	println()
}

func upgradeToTestonly(cur realm) {
	println("[SCENARIO] 3. Admin upgrades to testonly; all stored data reads back unchanged")
	dca.UpgradeImpl(cross(cur), testonlyPath)
	h.Eq(testonlyPath, dca.GetImplementationPackagePath())
	h.Eq(before, snapshot())
	h.CheckAll()
	h.Info("UpgradeImpl by admin")
	h.Detail("input", testonlyPath)
	h.Detail("result", "implementation is "+dca.GetImplementationPackagePath()+", stored data unchanged")
	println()
}

func runOrdersUnderTestonly(cur realm) {
	println("[SCENARIO] 4. Under testonly: rounds, claims, cancels, new orders, fees all exact")
	h.SetProtocolFeeHalted(0, cur, false)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // forwards the pending execution fee too
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)

	testing.SetRealm(dave)

	daveOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 333, 2)
	h.Eq(uint64(4), daveOrder.ID) // the order ID sequence continues
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob completed under testonly")
	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder)

	testing.SetRealm(h.AdminRealm)
	h.SetMaxClaimBatchSize(0, cur, 30)
	h.SetExecutionFeeRate(0, cur, 250)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID)
	h.ClaimGroupAll(0, cur, minuteID, 0, 10)
	println()
}

func blockCallsWhileLocked(cur realm) {
	println("[SCENARIO] 5. The execution lock blocks UpgradeImpl (021) and entry points (017)")
	testing.SetRealm(h.AdminRealm)
	dca.SetMaxClaimBatchSize(cross(cur), testonly.LockHook)
	h.Info(ufmt.Sprintf("SetMaxClaimBatchSize %d by admin: testonly holds the execution lock", testonly.LockHook))
	h.Info("UpgradeImpl to impl/v0 by admin")
	h.Aborts("[GNOSWAP-ORDER-DCA-021]", func() { dca.UpgradeImpl(cross(cur), v0Path) })
	h.Info("SetExecutionFeeRate 0 bps by admin")
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.SetExecutionFeeRate(cross(cur), 0) })
	testing.SetRealm(dave)
	h.Info(ufmt.Sprintf("Claim order #%d by dave", daveOrder.ID))
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.Claim(cross(cur), daveOrder.ID) })
	h.Info(ufmt.Sprintf("CancelOrder order #%d by dave", daveOrder.ID))
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.CancelOrder(cross(cur), daveOrder.ID) })
	h.Fund(0, cur, h.FooPath, 1000)
	h.Info("CreateOrder by dave: 500 FOO per round, 2 rounds")
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 500, 2) })
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Info("ExecuteGroup FOO>BAR:60:0 by keeper")
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.ExecuteGroup(cross(cur), minuteID, 0, 0) })
	h.Info("ClaimGroupOrders FOO>BAR:60:0 by keeper: startAfterID 0, maxCount 10")
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.ClaimGroupOrders(cross(cur), minuteID, 0, 10) })
	testing.SetRealm(h.AdminRealm)
	dca.SetMaxClaimBatchSize(cross(cur), testonly.UnlockHook)
	h.Eq(testonlyPath, dca.GetImplementationPackagePath())
	h.CheckAll()
	h.Info(ufmt.Sprintf("SetMaxClaimBatchSize %d by admin: testonly releases the execution lock", testonly.UnlockHook))
	println()
}

func rollBackToV0(cur realm) {
	println("[SCENARIO] 6. Roll back to v0: data unchanged, orders keep working")

	mid := snapshot()

	dca.UpgradeImpl(cross(cur), v0Path)
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Eq(mid, snapshot())
	h.Info("UpgradeImpl by admin")
	h.Detail("input", v0Path)
	h.Detail("result", "implementation is "+dca.GetImplementationPackagePath()+", stored data unchanged")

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
			group.ActiveOrderCount(), group.RoundMarkCount(), group.SlotOffset())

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
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 4000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 7500 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 11500 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 120s, slot offset 0, 700 FOO per round, 3 rounds
//     order   : #3 in FOO>BAR:120:0, rounds 1-3, deposit 2100 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 13600 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3492
//     round   : 1, sold 3500 FOO, swap out 3492 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3458 BAR, next round at 1234567980
//     escrow  : 10100 FOO, 3458 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 697
//     round   : 1, sold 700 FOO, swap out 697 BAR, router fee 1 BAR, execution fee 6 BAR
//     orders  : receive 691 BAR, next round at 1234568040
//     escrow  : 9400 FOO, 4149 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 987 BAR to alice, 987 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 9400 FOO, 3162 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3491
//     round   : 2, sold 3500 FOO, swap out 3491 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3457 BAR, next round at 1234568040
//     escrow  : 5900 FOO, 6653 BAR, pending execution fee 0 FOO / 34 BAR
// [INFO] Pending execution fee: 34 BAR
//
// [SCENARIO] 2. Only admin upgrades; unknown paths are rejected
// [INFO] UpgradeImpl to impl/testonly by alice (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] UpgradeImpl to impl/v9 by admin (not registered)
// [EXPECT] reverted with "initializer not found"
// [INFO] SetMaxClaimBatchSize 900001 by admin (the testonly lock hook, invalid under v0)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-012]"
// [INFO] Implementation stays gno.land/r/gnoswap/order/dca/impl/v0; stored data unchanged
//
// [SCENARIO] 3. Admin upgrades to testonly; all stored data reads back unchanged
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/testonly
//     result  : implementation is gno.land/r/gnoswap/order/dca/impl/testonly, stored data unchanged
//
// [SCENARIO] 4. Under testonly: rounds, claims, cancels, new orders, fees all exact
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3490
//     round   : 3, sold 3500 FOO, swap out 3490 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3456 BAR, next round at 1234568100
//     escrow  : 2400 FOO, 10075 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 697
//     round   : 2, sold 700 FOO, swap out 697 BAR, router fee 1 BAR, execution fee 6 BAR
//     orders  : receive 691 BAR, next round at 1234568160
//     escrow  : 1700 FOO, 10766 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 333 FOO per round, 2 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 4-5, deposit 666 FOO, next round at 1234568100
//     logs    : rounds 4-5
//     escrow  : 2366 FOO, 10766 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 7407 BAR to bob, 7407 BAR claimed in total, completed
//     escrow  : 2366 FOO, 3359 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #3 by carol
//     refund  : 700 FOO
//     paid    : 1381 BAR to carol, 1381 BAR claimed in total, completed
//     escrow  : 1666 FOO, 1978 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] SetMaxClaimBatchSize 30
// [INFO] SetExecutionFeeRate 250 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1333, amountOutMin 1329
//     round   : 4, sold 1333 FOO, swap out 1329 BAR, router fee 1 BAR, execution fee 33 BAR
//     orders  : receive 1296 BAR, next round at 1234568160
//     escrow  : 333 FOO, 3274 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 2947 BAR to alice, 3934 BAR claimed in total, completed
//     order #4: 323 BAR to dave, 323 BAR claimed in total, active, logs rounds 4-5
//     escrow  : 333 FOO, 4 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 5. The execution lock blocks UpgradeImpl (021) and entry points (017)
// [INFO] SetMaxClaimBatchSize 900001 by admin: testonly holds the execution lock
// [INFO] UpgradeImpl to impl/v0 by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021]"
// [INFO] SetExecutionFeeRate 0 bps by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
// [INFO] Claim order #4 by dave
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
// [INFO] CancelOrder order #4 by dave
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
// [INFO] CreateOrder by dave: 500 FOO per round, 2 rounds
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper: startAfterID 0, maxCount 10
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
// [INFO] SetMaxClaimBatchSize 900002 by admin: testonly releases the execution lock
//
// [SCENARIO] 6. Roll back to v0: data unchanged, orders keep working
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/v0
//     result  : implementation is gno.land/r/gnoswap/order/dca/impl/v0, stored data unchanged
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 333, amountOutMin 331
//     round   : 5, sold 333 FOO, swap out 331 BAR, router fee 0 BAR, execution fee 8 BAR
//     orders  : receive 323 BAR, next round at 1234568220
//     escrow  : 0 FOO, 327 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 1, claimed 1, next cursor 0
//     order #4: 322 BAR to dave, 645 BAR claimed in total, completed
//     escrow  : 0 FOO, 5 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: owners were paid 13367 BAR, 5 BAR dust stays in escrow
//
// [SCENARIO] done
