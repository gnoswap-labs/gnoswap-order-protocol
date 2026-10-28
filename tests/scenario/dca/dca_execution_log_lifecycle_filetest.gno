// PKGPATH: gno.land/r/demo/main

// DCA order - per-order execution log lifecycle. CreateOrder stores one log
// per round (start+1 .. end, amountIn = amountPerExecution); rounds do not
// touch them; Claim and ClaimGroupOrders release the logs of executed
// rounds, even when there is nothing to pay; a second claim releases
// nothing; CancelOrder and completion delete the rest with the order; an
// order joining an idle group gets logs for its own rounds only.
// GetExecutionLogs pages with count; ExecutionLogCount matches.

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

	alice, bob, carol, dave := h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave")

	println("[SCENARIO] 1. CreateOrder stores one log per round")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 4)
	expectLogs(aliceOrder.ID, 1, 4, 1000)
	logs, err := dca.GetExecutionLogs(aliceOrder.ID, 2)
	h.Ok(err == nil && len(logs) == 2 && logs[1].Round() == 2, "count pages the logs")
	logs, err = dca.GetExecutionLogs(aliceOrder.ID, 0)
	h.Ok(err == nil && len(logs) == 0, "count 0 returns none")
	_, err = dca.GetExecutionLogs(999, 10)
	h.Ok(err != nil, "unknown order")

	println("[SCENARIO] 2. Rounds keep the logs; a joiner gets logs for its own rounds")
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 500, 2)
	expectLogs(bobOrder.ID, 2, 3, 500)
	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1, 3) // earns less than a unit per round
	expectLogs(carolOrder.ID, 2, 4, 1)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	expectLogs(aliceOrder.ID, 1, 4, 1000) // executed rounds stay until a claim

	println("[SCENARIO] 3. Claim releases the executed rounds' logs; a second claim releases nothing")
	testing.SetRealm(alice)
	h.Ok(h.Claim(0, cur, aliceOrder) > 0, "alice is paid")
	expectLogs(aliceOrder.ID, 3, 4, 1000)
	h.Eq(int64(0), h.Claim(0, cur, aliceOrder))
	expectLogs(aliceOrder.ID, 3, 4, 1000)

	println("[SCENARIO] 4. A claim with nothing to pay still releases the executed logs")
	h.Eq(int64(0), dca.GetClaimableAmount(carolOrder.ID))
	debt := h.MustOrder(dca.GetOrder(carolOrder.ID)).DebtX128().ToString()

	testing.SetRealm(dave) // anyone
	h.Eq(int64(0), h.Claim(0, cur, carolOrder))
	expectLogs(carolOrder.ID, 3, 4, 1)
	h.Eq(debt, h.MustOrder(dca.GetOrder(carolOrder.ID)).DebtX128().ToString()) // nothing paid: debt kept

	println("[SCENARIO] 5. ClaimGroupOrders releases each examined order's logs")
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID) // round 3: bob's last
	h.ClaimGroupAll(0, cur, groupID, 0, 10)
	expectLogs(aliceOrder.ID, 4, 4, 1000)
	expectLogs(carolOrder.ID, 4, 4, 1)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob completed with his logs")
	_, err = dca.GetExecutionLogs(bobOrder.ID, 10)
	h.Ok(err != nil, "a completed order has no logs")

	println("[SCENARIO] 6. Cancel deletes the remaining logs with the order")
	testing.SetRealm(alice)
	h.Cancel(0, cur, aliceOrder)
	_, err = dca.GetExecutionLogs(aliceOrder.ID, 10)
	h.Ok(err != nil, "a cancelled order has no logs")
	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder)
	h.Eq(int64(0), h.ModelGroup(groupID).OrderAmount()) // the group is idle

	println("[SCENARIO] 7. An order joining the idle group gets logs for rounds 4..5")
	testing.SetRealm(dave)

	daveOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 700, 2)
	h.Eq(uint64(3), daveOrder.Start)
	expectLogs(daveOrder.ID, 4, 5, 700)
	testing.SetRealm(h.KeeperRealm)

	for h.ModelGroup(groupID).OrderAmount() > 0 {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	testing.SetRealm(dave)
	h.Claim(0, cur, daveOrder)
	h.Ok(!h.OrderExists(daveOrder.ID), "completed")

	println("[SCENARIO] done")
}

// expectLogs checks an order's unreleased logs are rounds first..last.
func expectLogs(orderID uint64, first uint64, last uint64, amountIn int64) {
	logs := h.ExecutionLogs(orderID)
	h.Eq(int(last-first+1), len(logs))
	h.Eq(int64(last-first+1), h.MustOrder(dca.GetOrder(orderID)).ExecutionLogCount())

	for i, l := range logs {
		h.Eq(first+uint64(i), l.Round())
		h.Eq(amountIn, l.AmountIn())
	}
}

// Output:
// [SCENARIO] 1. CreateOrder stores one log per round
// [SCENARIO] 2. Rounds keep the logs; a joiner gets logs for its own rounds
// [SCENARIO] 3. Claim releases the executed rounds' logs; a second claim releases nothing
// [SCENARIO] 4. A claim with nothing to pay still releases the executed logs
// [SCENARIO] 5. ClaimGroupOrders releases each examined order's logs
// [SCENARIO] 6. Cancel deletes the remaining logs with the order
// [SCENARIO] 7. An order joining the idle group gets logs for rounds 4..5
// [SCENARIO] done
