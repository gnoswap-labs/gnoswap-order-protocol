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
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice, bob, carol, dave, erin := h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave"), h.User("erin")

	println("[SCENARIO] 1. CreateOrder stores one log per three rounds")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 7)
	expectLogs(aliceOrder.ID, 1000, 1, 3, 4, 6, 7, 7)
	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 2)
	expectLogs(bobOrder.ID, 500, 1, 2)
	testing.SetRealm(dave)

	daveOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 300, 1)
	expectLogs(daveOrder.ID, 300, 1, 1)

	logs, err := dca.GetExecutionLogs(aliceOrder.ID, 2)
	h.Ok(err == nil && len(logs) == 2 && logs[1].FirstRound() == 4 && logs[1].RoundCount() == 3, "count pages the logs")
	logs, err = dca.GetExecutionLogs(aliceOrder.ID, 0)
	h.Ok(err == nil && len(logs) == 0, "count 0 returns none")
	_, err = dca.GetExecutionLogs(999, 10)
	h.Ok(err != nil, "unknown order")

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

	println("[SCENARIO] 3. Round 2: the keeper page completes bob; alice's first log stays")
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	gone(bobOrder.ID)
	expectLogs(aliceOrder.ID, 1000, 1, 3, 4, 6, 7, 7)

	println("[SCENARIO] 4. Carol joins after round 2: logs for rounds 3-5 and 6")
	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1, 4) // earns less than a unit per round
	expectLogs(carolOrder.ID, 1, 3, 5, 6, 6)

	println("[SCENARIO] 5. Round 3 completes alice's first log: her claim releases it")
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	expectLogs(aliceOrder.ID, 1000, 4, 6, 7, 7)
	h.Eq(int64(0), h.Claim(0, cur, aliceOrder)) // a second claim releases nothing more
	expectLogs(aliceOrder.ID, 1000, 4, 6, 7, 7)

	// Carol has nothing to claim yet: no payout, no release, debt kept.
	h.Eq(int64(0), dca.GetClaimableAmount(carolOrder.ID))
	debt := h.MustOrder(dca.GetOrder(carolOrder.ID)).DebtX128().ToString()

	testing.SetRealm(erin) // anyone
	h.Eq(int64(0), h.Claim(0, cur, carolOrder))
	expectLogs(carolOrder.ID, 1, 3, 5, 6, 6)
	h.Eq(debt, h.MustOrder(dca.GetOrder(carolOrder.ID)).DebtX128().ToString())

	println("[SCENARIO] 6. Rounds 4-5: the keeper page releases carol's 3-5 log, not alice's 4-6")
	testing.SetRealm(h.KeeperRealm)

	for i := 0; i < 2; i++ {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	expectLogs(carolOrder.ID, 1, 6, 6)
	expectLogs(aliceOrder.ID, 1000, 4, 6, 7, 7)

	println("[SCENARIO] 7. Round 6 ends carol (completed, logs gone) and releases alice's 4-6")
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	gone(carolOrder.ID)
	expectLogs(aliceOrder.ID, 1000, 7, 7)

	println("[SCENARIO] 8. Cancel deletes alice's last log with the order")
	testing.SetRealm(alice)

	refund, _ := h.Cancel(0, cur, aliceOrder)
	h.Eq(int64(1000), refund)
	gone(aliceOrder.ID)
	h.Eq(int64(0), h.ModelGroup(groupID).OrderAmount()) // the group is idle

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

	println("[SCENARIO] done")
}

// expectLogs checks an order's unreleased logs: pairs of first and last
// round, each selling amountIn per round.
func expectLogs(orderID uint64, amountIn int64, rounds ...uint64) {
	logs := h.ExecutionLogs(orderID)
	h.Eq(len(rounds)/2, len(logs))
	h.Eq(int64(len(rounds)/2), h.MustOrder(dca.GetOrder(orderID)).ExecutionLogCount())

	for i, l := range logs {
		h.Eq(rounds[2*i], l.FirstRound())
		h.Eq(rounds[2*i+1], l.LastRound())
		h.Eq(amountIn, l.AmountIn())
	}
}

// gone checks that a finished order and its logs are deleted.
func gone(orderID uint64) {
	h.Ok(!h.OrderExists(orderID), "finished order deleted")

	_, err := dca.GetExecutionLogs(orderID, 10)
	h.Ok(err != nil, "a finished order has no logs")
}

// Output:
// [INFO] keeper granted=keeper
// [SCENARIO] 1. CreateOrder stores one log per three rounds
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-7 deposit=7000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6 7]
// [INFO] escrow FOO=7000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=500 rounds=1-2 deposit=1000 next=1234567920
// [INFO] log order=2 logs=[1-2]
// [INFO] escrow FOO=8000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=dave group=FOO>BAR:60:0 amountPerExecution=300 rounds=1-1 deposit=300 next=1234567920
// [INFO] log order=3 logs=[1]
// [INFO] escrow FOO=8300 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. Round 1: a paying claim one round into a log releases nothing
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=1800 swapOut=1796 routerFee=2 executionFee=2 protocolFee=2 orderOut=1792 next=1234567980
// [INFO] escrow FOO=6500 BAR=1792 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=995 claimedAmount=995 debtX128=338770000845734292514648498065404797182 status=active
// [INFO] log order=1 logs=[1-3 4-6 7]
// [INFO] escrow FOO=6500 BAR=797 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=bob paid=497 claimedAmount=497 debtX128=338770000845734292514648498065404797182 status=active
// [INFO] log order=2 logs=[1-2]
// [INFO] escrow FOO=6500 BAR=300 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=dave paid=298 claimedAmount=298 debtX128=338770000845734292514648498065404797182 status=completed
// [INFO] escrow FOO=6500 BAR=2 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 3. Round 2: the keeper page completes bob; alice's first log stays
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=1500 swapOut=1496 routerFee=2 executionFee=2 protocolFee=2 orderOut=1492 next=1234568040
// [INFO] escrow FOO=5000 BAR=1494 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=10 examined=2 claimed=2 next=0
// [INFO] pay order=1 owner=alice paid=994 claimedAmount=1989 debtX128=677237528476427750839551774257536911510 status=active
// [INFO] log order=1 logs=[1-3 4-6 7]
// [INFO] pay order=2 owner=bob paid=497 claimedAmount=994 debtX128=677237528476427750839551774257536911510 status=completed
// [INFO] escrow FOO=5000 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 4. Carol joins after round 2: logs for rounds 3-5 and 6
// [INFO] create order=4 owner=carol group=FOO>BAR:60:0 amountPerExecution=1 rounds=3-6 deposit=4 next=1234568040
// [INFO] log order=4 logs=[3-5 6]
// [INFO] escrow FOO=5004 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 5. Round 3 completes alice's first log: her claim releases it
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=1001 swapOut=998 routerFee=1 executionFee=1 protocolFee=1 orderOut=996 next=1234568100
// [INFO] escrow FOO=4003 BAR=999 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=995 claimedAmount=2984 debtX128=1015820183274884004195716718315520066964 status=active
// [INFO] log order=1 logs=[4-6 7]
// [INFO] escrow FOO=4003 BAR=4 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=0 claimedAmount=2984 debtX128=1015820183274884004195716718315520066964 status=active
// [INFO] log order=1 logs=[4-6 7]
// [INFO] escrow FOO=4003 BAR=4 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=4 owner=carol paid=0 claimedAmount=0 debtX128=677237528476427750839551774257536911510 status=active
// [INFO] log order=4 logs=[3-5 6]
// [INFO] escrow FOO=4003 BAR=4 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 6. Rounds 4-5: the keeper page releases carol's 3-5 log, not alice's 4-6
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1001 swapOut=998 routerFee=1 executionFee=1 protocolFee=1 orderOut=996 next=1234568160
// [INFO] escrow FOO=3002 BAR=1000 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=1001 swapOut=998 routerFee=1 executionFee=1 protocolFee=1 orderOut=996 next=1234568220
// [INFO] escrow FOO=2001 BAR=1996 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=10 examined=2 claimed=2 next=0
// [INFO] pay order=1 owner=alice paid=1990 claimedAmount=4974 debtX128=1692985492871796510908046606431486377872 status=active
// [INFO] log order=1 logs=[4-6 7]
// [INFO] pay order=4 owner=carol paid=2 claimedAmount=2 debtX128=1692985492871796510908046606431486377872 status=active
// [INFO] log order=4 logs=[6]
// [INFO] escrow FOO=2001 BAR=4 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 7. Round 6 ends carol (completed, logs gone) and releases alice's 4-6
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=1001 swapOut=998 routerFee=1 executionFee=1 protocolFee=1 orderOut=996 next=1234568280
// [INFO] escrow FOO=1000 BAR=1000 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=10 examined=2 claimed=2 next=0
// [INFO] pay order=1 owner=alice paid=995 claimedAmount=5969 debtX128=2031568147670252764264211550489469533326 status=active
// [INFO] log order=1 logs=[7]
// [INFO] pay order=4 owner=carol paid=0 claimedAmount=2 debtX128=2031568147670252764264211550489469533326 status=completed
// [INFO] escrow FOO=1000 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 8. Cancel deletes alice's last log with the order
// [INFO] cancel order=1 owner=alice refund=1000 paid=0 claimedAmount=5969
// [INFO] escrow FOO=0 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 9. An order joining the idle group gets logs for rounds 7-9 and 10-11
// [INFO] create order=5 owner=erin group=FOO>BAR:60:0 amountPerExecution=700 rounds=7-11 deposit=3500 next=1234568220
// [INFO] log order=5 logs=[7-9 10-11]
// [INFO] escrow FOO=3500 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=7 executor=keeper amountIn=700 swapOut=697 routerFee=1 executionFee=1 protocolFee=1 orderOut=695 next=1234568280
// [INFO] escrow FOO=2800 BAR=700 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=8 executor=keeper amountIn=700 swapOut=697 routerFee=1 executionFee=1 protocolFee=1 orderOut=695 next=1234568340
// [INFO] escrow FOO=2100 BAR=1395 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=9 executor=keeper amountIn=700 swapOut=697 routerFee=1 executionFee=1 protocolFee=1 orderOut=695 next=1234568400
// [INFO] escrow FOO=1400 BAR=2090 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=10 executor=keeper amountIn=700 swapOut=697 routerFee=1 executionFee=1 protocolFee=1 orderOut=695 next=1234568460
// [INFO] escrow FOO=700 BAR=2785 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=11 executor=keeper amountIn=700 swapOut=697 routerFee=1 executionFee=1 protocolFee=1 orderOut=695 next=1234568520
// [INFO] escrow FOO=0 BAR=3480 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=5 owner=erin paid=3474 claimedAmount=3474 debtX128=3720827040599197279314535494525747440196 status=completed
// [INFO] escrow FOO=0 BAR=6 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] done
