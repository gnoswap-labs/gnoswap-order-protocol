// PKGPATH: gno.land/r/demo/main

// DCA order - implementation upgrade and rollback on live state:
// v0 -> testonly (v1) -> v0. Orders are created, executed, claimed,
// cancelled and deleted, and the config changes, on every version. A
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
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const (
	v0Path = "gno.land/r/gnoswap/order/dca/impl/v0"
	v1Path = "gno.land/r/gnoswap/order/dca/impl/testonly"
)

var (
	minuteID = h.FooBar(h.Minute)
	twoMinID = h.FooBar(120)

	alice, bob, carol, dave, erin, frank runtime.Realm

	aliceOrder, bobOrder, carolOrder *h.Order
	daveOrder, erinOrder, frankOrder *h.Order

	before string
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
	dave, erin, frank = h.User("dave"), h.User("erin"), h.User("frank")

	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Info("GetImplementationPackagePath: " + dca.GetImplementationPackagePath())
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
	dca.UpgradeImpl(cross(cur), v1Path)
	h.Eq(v1Path, dca.GetImplementationPackagePath())
	h.Eq(before, h.Snapshot())
	h.CheckAll()
	checkAllowances()
	h.Info("UpgradeImpl by admin")
	h.Detail("input", v1Path)
	h.Detail("result", "implementation is "+dca.GetImplementationPackagePath()+", stored data unchanged")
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

	// Carol cancels after two of her three rounds ran: her order is deleted
	// and the unexecuted round is refunded.
	testing.SetRealm(carol)

	refund, _ := h.Cancel(0, cur, carolOrder)
	h.Eq(int64(700), refund)
	h.Ok(!h.OrderExists(carolOrder.ID), "carol cancelled and deleted on v1")

	// The order ID sequence continues across the upgrade.
	testing.SetRealm(dave)

	daveOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 333, 3)
	h.Eq(uint64(4), daveOrder.ID)

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // bob's last round, dave's first

	// One page pays bob's last rounds (completing and deleting him) and dave.
	h.ClaimGroupAll(0, cur, minuteID, 0, 10)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob completed and deleted on v1")

	// Another halted round leaves a pending fee across the rollback.
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID)
	h.Ok(dca.GetPendingExecutionFeeAmount(h.BarPath) > 0, "pending execution fee before the rollback")

	checkAllowances()
	h.Info(ufmt.Sprintf("Before the rollback: live orders %s, pending execution fee %d BAR",
		liveOrderIDs(), dca.GetPendingExecutionFeeAmount(h.BarPath)))

	before = h.Snapshot()

	println()
}

func rollBackToV0(cur realm) {
	println("[SCENARIO] 4. Roll back v1 -> v0: switching back is allowed and every stored item reads back unchanged")
	testing.SetRealm(h.AdminRealm)
	dca.UpgradeImpl(cross(cur), v0Path)
	h.Eq(v0Path, dca.GetImplementationPackagePath())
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
	h.Detail("result", "implementation is "+dca.GetImplementationPackagePath()+", stored data unchanged")
	h.Detail("config", ufmt.Sprintf("execution fee %d bps, gap %d bps, claim batch %d, daily slot step %ds",
		config.ExecutionFeeRate(), config.MinExecutionGapRate(), config.MaxClaimBatchSize(), config.SlotStep(h.Day)))
	h.Detail("orders", "live "+liveOrderIDs()+", pending execution fee "+
		h.Amount(dca.GetPendingExecutionFeeAmount(h.BarPath), h.BarPath))
	println()
}

func settleEverythingOnV0(cur realm) {
	println("[SCENARIO] 5. On v0 again: run orders from before and after the rollback, cancel, settle to zero")

	// New orders continue the ID sequence, one restarting the idle group.
	testing.SetRealm(erin)

	erinOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 2)
	h.Eq(uint64(5), erinOrder.ID)

	testing.SetRealm(frank)

	frankOrder = h.Create(0, cur, h.FooPath, h.BarPath, 120, 0, 500, 2)
	h.Eq(uint64(6), frankOrder.ID)

	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, false)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // dave's last round, erin's first; forwards the pending fee
	h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)

	// Erin cancels after her first round: one round refunded.
	testing.SetRealm(erin)

	refund, _ := h.Cancel(0, cur, erinOrder)
	h.Eq(int64(1000), refund)

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID) // frank's last round
	h.ClaimGroupAll(0, cur, minuteID, 0, 10)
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
//     input   : gno.land/r/gnoswap/order/dca/impl/testonly
//     result  : implementation is gno.land/r/gnoswap/order/dca/impl/testonly, stored data unchanged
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
// [INFO] CancelOrder order #3 by carol
//     refund  : 700 FOO
//     paid    : 1381 BAR to carol, 1381 BAR claimed in total, completed
//     escrow  : 2500 FOO, 2433 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 333 FOO per round, 3 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 4-6, deposit 999 FOO, next round at 1234568100
//     logs    : rounds 4-6
//     escrow  : 3499 FOO, 2433 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2833, amountOutMin 2824
//     round   : 4, sold 2833 FOO, swap out 2824 BAR, router fee 4 BAR, execution fee 70 BAR
//     orders  : receive 2754 BAR, next round at 1234568160
//     escrow  : 666 FOO, 5187 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 2, claimed 2, next cursor 0
//     order #2: 4861 BAR to bob, 9800 BAR claimed in total, completed
//     order #4: 323 BAR to dave, 323 BAR claimed in total, active, logs rounds 4-6
//     escrow  : 666 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GnoSwap protocol fee halt true
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 333, amountOutMin 331
//     round   : 5, sold 333 FOO, swap out 331 BAR, router fee 0 BAR, execution fee 8 BAR
//     orders  : receive 323 BAR, next round at 1234568220
//     escrow  : 333 FOO, 334 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] Before the rollback: live orders [4], pending execution fee 8 BAR
//
// [SCENARIO] 4. Roll back v1 -> v0: switching back is allowed and every stored item reads back unchanged
// [INFO] UpgradeImpl by admin
//     input   : gno.land/r/gnoswap/order/dca/impl/v0
//     result  : implementation is gno.land/r/gnoswap/order/dca/impl/v0, stored data unchanged
//     config  : execution fee 250 bps, gap 3000 bps, claim batch 30, daily slot step 21600s
//     orders  : live [4], pending execution fee 8 BAR
//
// [SCENARIO] 5. On v0 again: run orders from before and after the rollback, cancel, settle to zero
// [INFO] CreateOrder by erin
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 6-7, deposit 2000 FOO, next round at 1234568220
//     logs    : rounds 6-7
//     escrow  : 2333 FOO, 334 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] CreateOrder by frank
//     input   : FOO -> BAR, interval 120s, slot offset 0, 500 FOO per round, 2 rounds
//     order   : #6 in FOO>BAR:120:0, rounds 3-4, deposit 1000 FOO, next round at 1234568160
//     logs    : rounds 3-4
//     escrow  : 3333 FOO, 334 BAR, pending execution fee 0 FOO / 8 BAR
// [INFO] GnoSwap protocol fee halt false
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1333, amountOutMin 1329
//     round   : 6, sold 1333 FOO, swap out 1329 BAR, router fee 1 BAR, execution fee 33 BAR
//     orders  : receive 1296 BAR, next round at 1234568280
//     escrow  : 2000 FOO, 1622 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 500, amountOutMin 498
//     round   : 3, sold 500 FOO, swap out 498 BAR, router fee 0 BAR, execution fee 12 BAR
//     orders  : receive 486 BAR, next round at 1234568280
//     escrow  : 1500 FOO, 2108 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #5 by erin
//     refund  : 1000 FOO
//     paid    : 972 BAR to erin, 972 BAR claimed in total, completed
//     escrow  : 500 FOO, 1136 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:120:0 by keeper
//     input   : expectedAmountIn 500, amountOutMin 498
//     round   : 4, sold 500 FOO, swap out 498 BAR, router fee 0 BAR, execution fee 12 BAR
//     orders  : receive 486 BAR, next round at 1234568400
//     escrow  : 0 FOO, 1622 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 1, claimed 1, next cursor 0
//     order #4: 646 BAR to dave, 969 BAR claimed in total, completed
//     escrow  : 0 FOO, 976 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:120:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 1, claimed 1, next cursor 0
//     order #6: 971 BAR to frank, 971 BAR claimed in total, completed
//     escrow  : 0 FOO, 5 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: owners were paid 16068 BAR, 5 BAR dust stays in escrow, no pending execution fee
//
// [SCENARIO] done
