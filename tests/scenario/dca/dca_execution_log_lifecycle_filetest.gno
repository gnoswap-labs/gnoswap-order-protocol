// PKGPATH: gno.land/r/demo/main

// DCA order - three-round execution logs. CreateOrder stores one log per
// three of the order's rounds (the last log takes the rest); rounds do not
// touch them; Claim and ClaimGroupOrders release a log only once all of its
// rounds executed, so a claim one or two rounds into a log releases
// nothing, even when it pays; completion and CancelOrder delete the rest
// with the order; an order joining an idle group gets logs for its own
// rounds only. GetExecutionLogs pages with count; ExecutionLogCount
// matches.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice, bob, carol, dave, erin    runtime.Realm
	aliceOrder, bobOrder, carolOrder *h.Order
	daveOrder                        *h.Order
)

func main(cur realm) {
	setup(cur)
	storeLogsOnCreate(cur)
	keepLogsAfterOneRound(cur)
	completeBobByKeeperPage(cur)
	storeLogsForLateJoiner(cur)
	releaseAliceFirstLog(cur)
	releaseCarolLogByKeeperPage(cur)
	endCarolAndReleaseAliceLog(cur)
	deleteLastLogOnCancel(cur)
	storeLogsForIdleGroupJoiner(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob, carol, dave, erin = h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave"), h.User("erin")

	println()
}

func storeLogsOnCreate(cur realm) {
	println("[SCENARIO] 1. CreateOrder stores one log per three rounds")

	testing.SetRealm(alice)

	aliceOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 7)
	expectLogs(aliceOrder.ID, 1000, 1, 3, 4, 6, 7, 7)
	testing.SetRealm(bob)

	bobOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 2)
	expectLogs(bobOrder.ID, 500, 1, 2)
	testing.SetRealm(dave)

	daveOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 300, 1)
	expectLogs(daveOrder.ID, 300, 1, 1)

	logs, err := dca.GetOrderExecutionLogs(aliceOrder.ID, 2)
	h.Ok(err == nil && len(logs) == 2 && logs[1].FirstRound() == 4 && logs[1].RoundCount() == 3, "count pages the logs")
	h.Info(ufmt.Sprintf("GetExecutionLogs order #%d, count 2: %d logs, the second covers rounds %d-%d", aliceOrder.ID, len(logs), logs[1].FirstRound(), logs[1].LastRound()))
	logs, err = dca.GetOrderExecutionLogs(aliceOrder.ID, 0)
	h.Ok(err == nil && len(logs) == 0, "count 0 returns none")
	h.Info(ufmt.Sprintf("GetExecutionLogs order #%d, count 0: %d logs", aliceOrder.ID, len(logs)))

	_, err = dca.GetOrderExecutionLogs(999, 10)
	h.Ok(err != nil, "unknown order")
	h.Info("GetExecutionLogs order #999, count 10: error, " + err.Error())

	println()
}

func keepLogsAfterOneRound(cur realm) {
	println("[SCENARIO] 2. Round 1: a paying claim one round into a log releases nothing")

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Ok(h.Claim(0, cur, aliceOrder) > 0, "alice is paid for round 1")
	expectLogs(aliceOrder.ID, 1000, 1, 3, 4, 6, 7, 7)
	testing.SetRealm(bob)
	h.Ok(h.Claim(0, cur, bobOrder) > 0, "bob is paid for round 1")
	expectLogs(bobOrder.ID, 500, 1, 2)
	testing.SetRealm(dave)
	h.Claim(0, cur, daveOrder) // dave's only round ran: completed with its log
	gone(daveOrder.ID)

	println()
}

func completeBobByKeeperPage(cur realm) {
	println("[SCENARIO] 3. Round 2: the keeper page completes bob; alice's first log stays")

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	gone(bobOrder.ID)
	expectLogs(aliceOrder.ID, 1000, 1, 3, 4, 6, 7, 7)

	println()
}

func storeLogsForLateJoiner(cur realm) {
	println("[SCENARIO] 4. Carol joins after round 2: logs for rounds 3-5 and 6, an empty claim changes nothing")

	testing.SetRealm(carol)

	// A dust order a round may still sell at the group's 15 bps maximum fee
	// rate: every round credits it two units, at least one after the fee.
	carolOrder = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3, 4)
	expectLogs(carolOrder.ID, 3, 3, 5, 6, 6)

	// Carol has nothing to claim before her first round: no payout, no release, debt kept.
	h.Eq(int64(0), dca.GetClaimableAmount(carolOrder.ID))
	h.Info(ufmt.Sprintf("GetClaimableAmount order #%d: 0 BAR", carolOrder.ID))

	debt := h.MustOrder(dca.GetOrder(carolOrder.ID)).DebtX128().ToString()

	testing.SetRealm(erin) // anyone
	h.Eq(int64(0), h.Claim(0, cur, carolOrder))
	expectLogs(carolOrder.ID, 3, 3, 5, 6, 6)
	h.Eq(debt, h.MustOrder(dca.GetOrder(carolOrder.ID)).DebtX128().ToString())
	h.Info(ufmt.Sprintf("Order #%d kept its debt: the empty claim changed nothing", carolOrder.ID))

	println()
}

func releaseAliceFirstLog(cur realm) {
	println("[SCENARIO] 5. Round 3 completes alice's first log: her claim releases it")

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	expectLogs(aliceOrder.ID, 1000, 4, 6, 7, 7)
	h.Eq(int64(0), h.Claim(0, cur, aliceOrder)) // a second claim releases nothing more
	expectLogs(aliceOrder.ID, 1000, 4, 6, 7, 7)

	println()
}

func releaseCarolLogByKeeperPage(cur realm) {
	println("[SCENARIO] 6. Rounds 4-5: the keeper page releases carol's 3-5 log, not alice's 4-6")

	testing.SetRealm(h.KeeperRealm)

	for i := 0; i < 2; i++ {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	expectLogs(carolOrder.ID, 3, 6, 6)
	expectLogs(aliceOrder.ID, 1000, 4, 6, 7, 7)

	println()
}

func endCarolAndReleaseAliceLog(cur realm) {
	println("[SCENARIO] 7. Round 6 ends carol (completed, logs gone) and releases alice's 4-6")

	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	gone(carolOrder.ID)
	expectLogs(aliceOrder.ID, 1000, 7, 7)

	println()
}

func deleteLastLogOnCancel(cur realm) {
	println("[SCENARIO] 8. Cancel deletes alice's last log with the order")

	testing.SetRealm(alice)

	refund, _ := h.Cancel(0, cur, aliceOrder)
	h.Eq(int64(1000), refund)
	gone(aliceOrder.ID)
	h.Eq(int64(0), h.ModelGroup(groupID).OrderAmount()) // the group is idle

	println()
}

func storeLogsForIdleGroupJoiner(cur realm) {
	println("[SCENARIO] 9. An order joining the idle group gets logs for rounds 7-9 and 10-11")

	testing.SetRealm(erin)

	erinOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 700, 5)
	h.Eq(uint64(6), erinOrder.Start)
	expectLogs(erinOrder.ID, 700, 7, 9, 10, 11)
	testing.SetRealm(h.KeeperRealm)

	for h.ModelGroup(groupID).OrderAmount() > 0 {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	testing.SetRealm(erin)
	h.Claim(0, cur, erinOrder)
	gone(erinOrder.ID)

	println()
}

// expectLogs checks an order's unreleased logs: pairs of first and last
// round, each selling amountIn per round.
func expectLogs(orderID uint64, amountIn int64, rounds ...uint64) {
	logs := h.ExecutionLogs(orderID)
	h.Eq(len(rounds)/2, len(logs))
	h.Eq(int64(len(rounds)/2), h.MustOrder(dca.GetOrder(orderID)).ExecutionLogCount())

	ranges := ""

	for i, l := range logs {
		h.Eq(rounds[2*i], l.FirstRound())
		h.Eq(rounds[2*i+1], l.LastRound())
		h.Eq(amountIn, l.AmountIn())

		if i > 0 {
			ranges += ", "
		}

		ranges += ufmt.Sprintf("%d-%d", l.FirstRound(), l.LastRound())
	}

	h.Info(ufmt.Sprintf("GetExecutionLogs order #%d: rounds %s, %d FOO per round", orderID, ranges, amountIn))
}

// gone checks that a finished order and its logs are deleted.
func gone(orderID uint64) {
	h.Ok(!h.OrderExists(orderID), "finished order deleted")

	_, err := dca.GetOrderExecutionLogs(orderID, 10)
	h.Ok(err != nil, "a finished order has no logs")
	h.Info(ufmt.Sprintf("Order #%d is deleted with its logs", orderID))
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 1. CreateOrder stores one log per three rounds
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 7 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-7, deposit 7000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6, 7
//     escrow  : 7000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionLogs order #1: rounds 1-3, 4-6, 7-7, 1000 FOO per round
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 2 rounds, execution fee 15 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 1000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 8000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionLogs order #2: rounds 1-2, 500 FOO per round
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 300 FOO per round, 1 rounds, execution fee 15 bps
//     order   : #3 in FOO>BAR:60:0, rounds 1, deposit 300 FOO, next round at 1234567920
//     logs    : rounds 1
//     escrow  : 8300 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetExecutionLogs order #3: rounds 1-1, 300 FOO per round
// [INFO] GetExecutionLogs order #1, count 2: 2 logs, the second covers rounds 4-6
// [INFO] GetExecutionLogs order #1, count 0: 0 logs
// [INFO] GetExecutionLogs order #999, count 10: error, [GNOSWAP-ORDER-DCA-006] order not found || orderId(999)
//
// [SCENARIO] 2. Round 1: a paying claim one round into a log releases nothing
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1800, amountOutMin 1798
//     round   : 1, sold 1800 FOO, swap out 1798 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1798 BAR before their execution fees, next round at 1234567980
//     escrow  : 6500 FOO, 1798 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 997 BAR to alice, 997 BAR claimed in total, execution fee 1 BAR at 15 bps, active
//     logs    : rounds 1-3, 4-6, 7
//     escrow  : 6500 FOO, 801 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] GetExecutionLogs order #1: rounds 1-3, 4-6, 7-7, 1000 FOO per round
// [INFO] Claim order #2 by bob
//     paid    : 499 BAR to bob, 499 BAR claimed in total, execution fee 0 BAR at 15 bps, active
//     logs    : rounds 1-2
//     escrow  : 6500 FOO, 302 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] GetExecutionLogs order #2: rounds 1-2, 500 FOO per round
// [INFO] Claim order #3 by dave
//     paid    : 299 BAR to dave, 299 BAR claimed in total, execution fee 0 BAR at 15 bps, completed
//     escrow  : 6500 FOO, 3 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] Order #3 is deleted with its logs
//
// [SCENARIO] 3. Round 2: the keeper page completes bob; alice's first log stays
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1498
//     round   : 2, sold 1500 FOO, swap out 1498 BAR, max order fee rate 15 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 1498 BAR before their execution fees, next round at 1234568040
//     escrow  : 5000 FOO, 1500 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 997 BAR to alice, 1994 BAR claimed in total, execution fee 2 BAR at 15 bps, active, logs rounds 1-3, 4-6, 7
//     order #2: 498 BAR to bob, 997 BAR claimed in total, execution fee 1 BAR at 15 bps, completed
//     escrow  : 5000 FOO, 5 BAR, pending execution fee 0 FOO / 2 BAR
// [INFO] Order #2 is deleted with its logs
// [INFO] GetExecutionLogs order #1: rounds 1-3, 4-6, 7-7, 1000 FOO per round
//
// [SCENARIO] 4. Carol joins after round 2: logs for rounds 3-5 and 6, an empty claim changes nothing
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3 FOO per round, 4 rounds, execution fee 15 bps
//     order   : #4 in FOO>BAR:60:0, rounds 3-6, deposit 12 FOO, next round at 1234568040
//     logs    : rounds 3-5, 6
//     escrow  : 5012 FOO, 5 BAR, pending execution fee 0 FOO / 2 BAR
// [INFO] GetExecutionLogs order #4: rounds 3-5, 6-6, 3 FOO per round
// [INFO] GetClaimableAmount order #4: 0 BAR
// [INFO] Claim order #4 by erin
//     paid    : 0 BAR to carol, 0 BAR claimed in total, execution fee 0 BAR at 15 bps, active
//     logs    : rounds 3-5, 6
//     escrow  : 5012 FOO, 5 BAR, pending execution fee 0 FOO / 2 BAR
// [INFO] GetExecutionLogs order #4: rounds 3-5, 6-6, 3 FOO per round
// [INFO] Order #4 kept its debt: the empty claim changed nothing
//
// [SCENARIO] 5. Round 3 completes alice's first log: her claim releases it
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1003, amountOutMin 1001
//     round   : 3, sold 1003 FOO, swap out 1001 BAR, max order fee rate 15 bps, pending execution fee forwarded 2 BAR
//     orders  : receive 1001 BAR before their execution fees, next round at 1234568100
//     escrow  : 4009 FOO, 1004 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 996 BAR to alice, 2990 BAR claimed in total, execution fee 4 BAR at 15 bps, active
//     logs    : rounds 4-6, 7
//     escrow  : 4009 FOO, 8 BAR, pending execution fee 0 FOO / 2 BAR
// [INFO] GetExecutionLogs order #1: rounds 4-6, 7-7, 1000 FOO per round
// [INFO] Claim order #1 by alice
//     paid    : 0 BAR to alice, 2990 BAR claimed in total, execution fee 4 BAR at 15 bps, active
//     logs    : rounds 4-6, 7
//     escrow  : 4009 FOO, 8 BAR, pending execution fee 0 FOO / 2 BAR
// [INFO] GetExecutionLogs order #1: rounds 4-6, 7-7, 1000 FOO per round
//
// [SCENARIO] 6. Rounds 4-5: the keeper page releases carol's 3-5 log, not alice's 4-6
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1003, amountOutMin 1001
//     round   : 4, sold 1003 FOO, swap out 1001 BAR, max order fee rate 15 bps, pending execution fee forwarded 2 BAR
//     orders  : receive 1001 BAR before their execution fees, next round at 1234568160
//     escrow  : 3006 FOO, 1007 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1003, amountOutMin 1001
//     round   : 5, sold 1003 FOO, swap out 1001 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 1001 BAR before their execution fees, next round at 1234568220
//     escrow  : 2003 FOO, 2008 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 1993 BAR to alice, 4983 BAR claimed in total, execution fee 7 BAR at 15 bps, active, logs rounds 4-6, 7
//     order #4: 8 BAR to carol, 8 BAR claimed in total, execution fee 0 BAR at 15 bps, active, logs rounds 6
//     escrow  : 2003 FOO, 7 BAR, pending execution fee 0 FOO / 3 BAR
// [INFO] GetExecutionLogs order #4: rounds 6-6, 3 FOO per round
// [INFO] GetExecutionLogs order #1: rounds 4-6, 7-7, 1000 FOO per round
//
// [SCENARIO] 7. Round 6 ends carol (completed, logs gone) and releases alice's 4-6
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1003, amountOutMin 1001
//     round   : 6, sold 1003 FOO, swap out 1001 BAR, max order fee rate 15 bps, pending execution fee forwarded 3 BAR
//     orders  : receive 1001 BAR before their execution fees, next round at 1234568280
//     escrow  : 1000 FOO, 1005 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
//     result  : examined 2, claimed 2, next cursor 0
//     order #1: 997 BAR to alice, 5980 BAR claimed in total, execution fee 8 BAR at 15 bps, active, logs rounds 7
//     order #4: 2 BAR to carol, 10 BAR claimed in total, execution fee 0 BAR at 15 bps, completed
//     escrow  : 1000 FOO, 6 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] Order #4 is deleted with its logs
// [INFO] GetExecutionLogs order #1: rounds 7-7, 1000 FOO per round
//
// [SCENARIO] 8. Cancel deletes alice's last log with the order
// [INFO] CancelOrder order #1 by alice
//     refund  : 1000 FOO
//     paid    : 0 BAR to alice, 5980 BAR claimed in total, execution fee 8 BAR at 15 bps, completed
//     escrow  : 0 FOO, 6 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] Order #1 is deleted with its logs
//
// [SCENARIO] 9. An order joining the idle group gets logs for rounds 7-9 and 10-11
// [INFO] CreateOrder by erin
//     input   : FOO -> BAR, interval 60s, slot offset 0, 700 FOO per round, 5 rounds, execution fee 15 bps
//     order   : #5 in FOO>BAR:60:0, rounds 7-11, deposit 3500 FOO, next round at 1234568220
//     logs    : rounds 7-9, 10-11
//     escrow  : 3500 FOO, 6 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] GetExecutionLogs order #5: rounds 7-9, 10-11, 700 FOO per round
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 698
//     round   : 7, sold 700 FOO, swap out 698 BAR, max order fee rate 15 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 698 BAR before their execution fees, next round at 1234568280
//     escrow  : 2800 FOO, 703 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 698
//     round   : 8, sold 700 FOO, swap out 698 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 698 BAR before their execution fees, next round at 1234568340
//     escrow  : 2100 FOO, 1401 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 698
//     round   : 9, sold 700 FOO, swap out 698 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 698 BAR before their execution fees, next round at 1234568400
//     escrow  : 1400 FOO, 2099 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 698
//     round   : 10, sold 700 FOO, swap out 698 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 698 BAR before their execution fees, next round at 1234568460
//     escrow  : 700 FOO, 2797 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 700, amountOutMin 698
//     round   : 11, sold 700 FOO, swap out 698 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 698 BAR before their execution fees, next round at 1234568520
//     escrow  : 0 FOO, 3495 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #5 by erin
//     paid    : 3484 BAR to erin, 3484 BAR claimed in total, execution fee 5 BAR at 15 bps, completed
//     escrow  : 0 FOO, 11 BAR, pending execution fee 0 FOO / 5 BAR
// [INFO] Order #5 is deleted with its logs
//
// [SCENARIO] done
