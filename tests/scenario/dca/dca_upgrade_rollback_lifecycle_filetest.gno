// PKGPATH: gno.land/r/demo/main

// DCA order - implementation upgrade and rollback on live state:
// v0 -> v1 -> v0, where v1 (gno.land/r/gnoswap/order/dca/impl/v1) is a
// test-only full copy of impl/v0 registered with the proxy like GnoSwap's
// implements/v2_valid fixtures. UpgradeImpl runs v1's registered
// initializer exactly once per switch to v1 (InitializeCount), and never on
// the switch back. Orders are created, executed, claimed, cancelled and
// deleted, and the config changes, on every version. Each order's logs are
// released by the implementation that created it: a release across
// versions reverts (see dca_upgrade_filetest step 6). A
// GnoSwap protocol fee halt leaves a pending execution fee across each
// switch. At each switch GetImplementationPackagePath follows the switch and
// every stored item reads back unchanged: config, groups (round,
// orderAmount, accumulator, schedule), orders with their debt, claims and
// execution logs, both order indexes, claimable output, pending execution
// fees and the protocol fee allowances; the order ID sequence continues.
// Switching back to v0, a previously active path, is allowed.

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

	alice, bob, carol, dave, erin, frank, gina runtime.Realm

	aliceOrder, bobOrder, carolOrder *h.Order
	daveOrder, erinOrder, frankOrder *h.Order
	ginaOrder                        *h.Order

	before    string
	initCount int
)

func main(cur realm) {
	setup(cur)
	createAndExecuteOnV0(cur)
	upgradeToV1(cur)
	changeOrdersAndConfigOnV1(cur)
	rollBackToV0(cur)
	settleEverythingOnV0(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)
	dca.AddAllowedInterval(cross(cur), 120)
	h.Info("AddAllowedInterval by admin")
	h.Detail("input", "interval 120s")
	h.Detail("result", "allowed intervals "+h.JoinInt64s(h.Config().AllowedIntervals()))

	alice, bob, carol = h.User("alice"), h.User("bob"), h.User("carol")
	dave, erin, frank, gina = h.User("dave"), h.User("erin"), h.User("frank"), h.User("gina")

	h.Eq(v0Path, dca.GetImplementationPackagePath())

	initCount = implv1.InitializeCount()
	h.Eq(0, initCount) // registering v1 does not run its initializer
	h.Info("GetImplementationPackagePath: " + dca.GetImplementationPackagePath())
	h.Detail("v1 init", ufmt.Sprintf("registered, initializer runs: %d", initCount))
	println()
}

func createAndExecuteOnV0(cur realm) {
	println("[SCENARIO] 1. On v0: create orders in two groups, run rounds, claim, delete a completed order")

	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 2)

	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2500, 4)

	testing.SetRealm(carol)

	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, 120, 0, 700, 3)
	h.Eq(uint64(3), carolOrder.ID)

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID)
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // alice's last round

	// Claiming alice's last round completes and deletes her order.
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	h.Ok(!h.OrderExists(aliceOrder.ID), "alice completed and deleted on v0")
	h.Eq(0, len(dca.GetOrderIDsByOwner(alice.Address(), 0, 10)))

	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder) // a partial claim; bob stays active

	// GnoSwap protocol fee halt: the next round's execution fee stays pending.
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)
	h.Ok(dca.GetPendingExecutionFeeAmount(h.BarPath) > 0, "pending execution fee before the upgrade")

	checkAllowances()
	h.Info(ufmt.Sprintf("Before the upgrade: live orders %s, pending execution fee %d BAR",
		liveOrderIDs(), dca.GetPendingExecutionFeeAmount(h.BarPath)))

	before = h.Snapshot()
	h.Ok(!strings.Contains(before, "%!"), before)
	println()
}

func upgradeToV1(cur realm) {
	println("[SCENARIO] 2. Upgrade v0 -> v1: every stored item reads back unchanged")
	testing.SetRealm(h.AdminRealm)

	from := dca.GetImplementationPackagePath()
	dca.UpgradeImpl(cross(cur), v1Path)
	h.Eq(v1Path, dca.GetImplementationPackagePath())
	h.Eq(initCount+1, implv1.InitializeCount()) // v1's upgrade initializer ran once
	initCount = implv1.InitializeCount()

	h.Eq(before, h.Snapshot())
	h.CheckAll()
	checkAllowances()
	h.Info("UpgradeImpl by admin")
	h.Detail("input", v1Path)
	h.Detail("result", "implementation "+from+" -> "+dca.GetImplementationPackagePath()+", stored data unchanged")
	h.Detail("v1 init", ufmt.Sprintf("initializer runs: %d", initCount))
	h.Detail("orders", "live "+liveOrderIDs()+", pending execution fee "+
		h.Amount(dca.GetPendingExecutionFeeAmount(h.BarPath), h.BarPath))
	println()
}

func changeOrdersAndConfigOnV1(cur realm) {
	println("[SCENARIO] 3. On v1: change config, run rounds, cancel, create, claim pages, delete orders")
	testing.SetRealm(h.AdminRealm)
	h.SetExecutionFeeRate(0, cur, 250)
	h.SetMinExecutionGapRate(0, cur, 3000)
	h.SetMaxClaimBatchSize(0, cur, 30)
	dca.SetSlotStep(cross(cur), h.Day, 6*h.Hour)
	h.Eq(6*h.Hour, h.Config().SlotStep(h.Day))
	h.Info("SetSlotStep by admin")
	h.Detail("input", "interval 86400s, step 21600s")

	// Collection resumes; the next BAR round forwards the pending fee too.
	h.SetProtocolFeeHalted(0, cur, false)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID)
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))

	// New orders on v1 continue the ID sequence across the upgrade.
	testing.SetRealm(dave)

	daveOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 333, 2)
	h.Eq(uint64(4), daveOrder.ID)

	testing.SetRealm(erin)

	erinOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 400, 3)
	h.Eq(uint64(5), erinOrder.ID)

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // bob's last round, dave's and erin's first

	// Erin cancels her v1 order after one of three rounds: v1 deletes it
	// and refunds the two unexecuted rounds.
	testing.SetRealm(erin)

	refund, _ := h.Cancel(0, cur, erinOrder)
	h.Eq(int64(800), refund)
	h.Ok(!h.OrderExists(erinOrder.ID), "erin cancelled and deleted on v1")

	// A claim page after bob (created on v0) pays dave's first round.
	testing.SetRealm(h.KeeperRealm)
	h.ClaimGroup(0, cur, minuteID, bobOrder.ID, 10)

	// Another halted round leaves a pending fee across the rollback.
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // dave's last round
	h.Ok(dca.GetPendingExecutionFeeAmount(h.BarPath) > 0, "pending execution fee before the rollback")

	// Dave's claim completes and deletes his v1 order on v1.
	testing.SetRealm(dave)
	h.Claim(0, cur, daveOrder)
	h.Ok(!h.OrderExists(daveOrder.ID), "dave completed and deleted on v1")
	h.Eq(initCount, implv1.InitializeCount()) // entry points do not rerun the initializer

	checkAllowances()
	h.Info(ufmt.Sprintf("Before the rollback: live orders %s, pending execution fee %d BAR",
		liveOrderIDs(), dca.GetPendingExecutionFeeAmount(h.BarPath)))

	before = h.Snapshot()

	println()
}

func rollBackToV0(cur realm) {
	println("[SCENARIO] 4. Roll back v1 -> v0: switching back is allowed and every stored item reads back unchanged")
	testing.SetRealm(h.AdminRealm)

	from := dca.GetImplementationPackagePath()
	dca.UpgradeImpl(cross(cur), v0Path)
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Eq(initCount, implv1.InitializeCount()) // only v0's initializer runs
	h.Eq(before, h.Snapshot())
	h.CheckAll()
	checkAllowances()

	// The config set on v1 is kept.
	config := h.Config()
	h.Eq(int64(250), config.ExecutionFeeRate())
	h.Eq(int64(3000), config.MinExecutionGapRate())
	h.Eq(int64(30), config.MaxClaimBatchSize())
	h.Eq(6*h.Hour, config.SlotStep(h.Day))

	h.Info("UpgradeImpl by admin")
	h.Detail("input", v0Path)
	h.Detail("result", "implementation "+from+" -> "+dca.GetImplementationPackagePath()+", stored data unchanged")
	h.Detail("v1 init", ufmt.Sprintf("initializer runs: %d (unchanged)", initCount))
	h.Detail("config", ufmt.Sprintf("execution fee %d bps, gap %d bps, claim batch %d, daily slot step %ds",
		config.ExecutionFeeRate(), config.MinExecutionGapRate(), config.MaxClaimBatchSize(), config.SlotStep(h.Day)))
	h.Detail("orders", "live "+liveOrderIDs()+", pending execution fee "+
		h.Amount(dca.GetPendingExecutionFeeAmount(h.BarPath), h.BarPath))
	println()
}

func settleEverythingOnV0(cur realm) {
	println("[SCENARIO] 5. On v0 again: settle the v0 orders, run orders created after the rollback, settle to zero")

	// bob and carol were created on v0, so v0 releases their logs.
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob completed and deleted on v0")

	// Carol cancels after two of her three rounds ran: one round refunded.
	testing.SetRealm(carol)

	refund, _ := h.Cancel(0, cur, carolOrder)
	h.Eq(int64(700), refund)
	h.Ok(!h.OrderExists(carolOrder.ID), "carol cancelled and deleted on v0")

	// New orders continue the ID sequence, one restarting the idle group.
	testing.SetRealm(frank)

	frankOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 2)
	h.Eq(uint64(6), frankOrder.ID)

	testing.SetRealm(gina)

	ginaOrder = h.Create(0, cur, h.FooPath, h.BarPath, 120, 0, 500, 2)
	h.Eq(uint64(7), ginaOrder.ID)

	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, false)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // frank's first round; forwards the pending fee
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)

	// Frank cancels after his first round: one round refunded.
	testing.SetRealm(frank)

	refund, _ = h.Cancel(0, cur, frankOrder)
	h.Eq(int64(1000), refund)

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID) // gina's last round
	h.ClaimGroupAll(0, cur, twoMinID, 0, 10)

	for _, o := range h.Orders() {
		h.Ok(!h.OrderExists(o.ID), "every order settled and deleted")
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	checkAllowances()
	h.Info(ufmt.Sprintf("Total: owners were paid %d BAR, %d BAR dust stays in escrow, no pending execution fee",
		h.TotalPaid(h.BarPath), h.Escrow(h.BarPath)))
	println()
}

// checkAllowances checks that no approval to protocol_fee is left behind.
func checkAllowances() {
	fooAllowance, barAllowance := h.ProtocolFeeAllowances()
	h.Eq(int64(0), fooAllowance)
	h.Eq(int64(0), barAllowance)
}

func liveOrderIDs() string {
	ids := []uint64{}

	for _, o := range h.Orders() {
		if h.OrderExists(o.ID) {
			ids = append(ids, o.ID)
		}
	}

	if len(ids) == 0 {
		return "none"
	}

	return h.JoinUint64s(ids)
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] AddAllowedInterval by admin
//     input   : interval 120s
//     result  : allowed intervals [60 120 3600 86400 604800 2592000]
// [INFO] GetImplementationPackagePath: gno.land/r/gnoswap/order/dca/impl/v0
//     v1 init : registered, initializer runs: 0
//
// [SCENARIO] 1. On v0: create orders in two groups, run rounds, claim, delete a completed order
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-2, deposit 2000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 2000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 4 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-4, deposit 10000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 12000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 120s, slot offset 0, 700 FOO per round, 3 rounds
//     order   : #3 in FOO>BAR:120:0, rounds 1-3, deposit 2100 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 14100 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3492
//     round   : 1, sold 3500 FOO, swap out 3492 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3458 BAR, next round at 1234567980
//     escrow  : 10600 FOO, 3458 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 697
//     round   : 1, sold 700 FOO, swap out 697 BAR, router fee 1 BAR, execution fee 6 BAR
//     orders  : receive 691 BAR, next round at 1234568040
//     escrow  : 9900 FOO, 4149 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3500, amountOutMin 3491
//     round   : 2, sold 3500 FOO, swap out 3491 BAR, router fee 5 BAR, execution fee 34 BAR
//     orders  : receive 3457 BAR, next round at 1234568040
//     escrow  : 6400 FOO, 7606 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 1975 BAR to alice, 1975 BAR claimed in total, completed
//     escrow  : 6400 FOO, 5631 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by bob
//     paid    : 4939 BAR to bob, 4939 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 6400 FOO, 692 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 697
//     round   : 2, sold 700 FOO, swap out 697 BAR, router fee 1 BAR, execution fee 6 BAR
//     orders  : receive 691 BAR, next round at 1234568160
//     escrow  : 5700 FOO, 1389 BAR, pending execution fee 0 FOO / 6 BAR
// [INFO] Before the upgrade: live orders [2 3], pending execution fee 6 BAR
//
// [SCENARIO] 2. Upgrade v0 -> v1: every stored item reads back unchanged
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/v1
//     result  : implementation gno.land/r/gnoswap/order/dca/impl/v0 -> gno.land/r/gnoswap/order/dca/impl/v1, stored data unchanged
//     v1 init : initializer runs: 1
//     orders  : live [2 3], pending execution fee 6 BAR
//
// [SCENARIO] 3. On v1: change config, run rounds, cancel, create, claim pages, delete orders
// [INFO] SetExecutionFeeRate 250 bps
// [INFO] SetMinExecutionGapRate 3000 bps
// [INFO] SetMaxClaimBatchSize 30
// [INFO] SetSlotStep by admin
//     input   : interval 86400s, step 21600s
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2500, amountOutMin 2493
//     round   : 3, sold 2500 FOO, swap out 2493 BAR, router fee 3 BAR, execution fee 62 BAR
//     orders  : receive 2431 BAR, next round at 1234568100
//     escrow  : 3200 FOO, 3814 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 333 FOO per round, 2 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 4-5, deposit 666 FOO, next round at 1234568100
//     logs    : rounds 4-5
//     escrow  : 3866 FOO, 3814 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by erin
//     input   : FOO -> BAR, interval 60s, slot offset 0, 400 FOO per round, 3 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 4-6, deposit 1200 FOO, next round at 1234568100
//     logs    : rounds 4-6
//     escrow  : 5066 FOO, 3814 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3233, amountOutMin 3223
//     round   : 4, sold 3233 FOO, swap out 3223 BAR, router fee 4 BAR, execution fee 80 BAR
//     orders  : receive 3143 BAR, next round at 1234568160
//     escrow  : 1833 FOO, 6957 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #5 by erin
//     refund  : 800 FOO
//     paid    : 388 BAR to erin, 388 BAR claimed in total, completed
//     escrow  : 1033 FOO, 6569 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 2, maxCount 10
//     result  : examined 1, claimed 1, next cursor 0
//     order #4: 323 BAR to dave, 323 BAR claimed in total, active, logs rounds 4-5
//     escrow  : 1033 FOO, 6246 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 333, amountOutMin 331
//     round   : 5, sold 333 FOO, swap out 331 BAR, router fee 0 BAR, execution fee 8 BAR
//     orders  : receive 323 BAR, next round at 1234568220
//     escrow  : 700 FOO, 6577 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] Claim order #4 by dave
//     paid    : 322 BAR to dave, 645 BAR claimed in total, completed
//     escrow  : 700 FOO, 6255 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] Before the rollback: live orders [2 3], pending execution fee 8 BAR
//
// [SCENARIO] 4. Roll back v1 -> v0: switching back is allowed and every stored item reads back unchanged
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/v0
//     result  : implementation gno.land/r/gnoswap/order/dca/impl/v1 -> gno.land/r/gnoswap/order/dca/impl/v0, stored data unchanged
//     v1 init : initializer runs: 1 (unchanged)
//     config  : execution fee 250 bps, gap 3000 bps, claim batch 30, daily slot step 21600s
//     orders  : live [2 3], pending execution fee 8 BAR
//
// [SCENARIO] 5. On v0 again: settle the v0 orders, run orders created after the rollback, settle to zero
// [INFO] Claim order #2 by bob
//     paid    : 4861 BAR to bob, 9800 BAR claimed in total, completed
//     escrow  : 700 FOO, 1394 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] CancelOrder order #3 by carol
//     refund  : 700 FOO
//     paid    : 1381 BAR to carol, 1381 BAR claimed in total, completed
//     escrow  : 0 FOO, 13 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] CreateOrder by frank
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #6 in FOO>BAR:60:0, rounds 6-7, deposit 2000 FOO, next round at 1234568160
//     logs    : rounds 6-7
//     escrow  : 2000 FOO, 13 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] CreateOrder by gina
//     input   : FOO -> BAR, interval 120s, slot offset 0, 500 FOO per round, 2 rounds
//     order   : #7 in FOO>BAR:120:0, rounds 3-4, deposit 1000 FOO, next round at 1234568160
//     logs    : rounds 3-4
//     escrow  : 3000 FOO, 13 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 996
//     round   : 6, sold 1000 FOO, swap out 996 BAR, router fee 1 BAR, execution fee 24 BAR
//     orders  : receive 972 BAR, next round at 1234568220
//     escrow  : 2000 FOO, 977 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 500, amountOutMin 498
//     round   : 3, sold 500 FOO, swap out 498 BAR, router fee 0 BAR, execution fee 12 BAR
//     orders  : receive 486 BAR, next round at 1234568280
//     escrow  : 1500 FOO, 1463 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #6 by frank
//     refund  : 1000 FOO
//     paid    : 971 BAR to frank, 971 BAR claimed in total, completed
//     escrow  : 500 FOO, 492 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 500, amountOutMin 498
//     round   : 4, sold 500 FOO, swap out 498 BAR, router fee 0 BAR, execution fee 12 BAR
//     orders  : receive 486 BAR, next round at 1234568400
//     escrow  : 0 FOO, 978 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:120:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 1, claimed 1, next cursor 0
//     order #7: 971 BAR to gina, 971 BAR claimed in total, completed
//     escrow  : 0 FOO, 7 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: owners were paid 16131 BAR, 7 BAR dust stays in escrow, no pending execution fee
//
// [SCENARIO] done
