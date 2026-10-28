// PKGPATH: gno.land/r/demo/main

// DCA order - order halt switches (gno.land/r/gnoswap/order/halt) for
// targets dca and all, operations execute and withdraw. For each switch
// every DCA entry point (CreateOrder, ExecuteGroup, Claim, CancelOrder,
// ClaimGroupOrders) is either rejected with
// [GNOSWAP-ORDER-DCA-031] and no state change, or runs with exact amounts.
// Halting the limit target has no effect; lifting a halt resumes rounds.

package main

import (
	"chain/runtime"
	"strings"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/halt"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID  = h.FooBar(h.Minute)
	users    = []runtime.Realm{}
	owners   = map[uint64]runtime.Realm{}
	nextUser = 0
	all      = []*h.Order{}
)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 100)

	for i := 0; i < 12; i++ {
		users = append(users, h.User(ufmt.Sprintf("user%d", i)))
	}

	for i := 0; i < 4; i++ {
		newOrder(cur)
	}

	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)

	every := []string{"create", "execute", "claim", "cancel", "claimGroup"}
	withdrawBlocked := []string{"execute", "claim", "cancel", "claimGroup"}
	cases := []struct {
		target, operation string
		blocked           []string
	}{
		// An execute halt stops rounds and the new orders that would join them;
		// a withdraw halt stops withdrawals and rounds, not new orders.
		{halt.TargetDCA, halt.OperationExecute, []string{"create", "execute"}},
		{halt.TargetDCA, halt.OperationWithdraw, withdrawBlocked},
		{halt.TargetAll, halt.OperationExecute, []string{"create", "execute"}},
		{halt.TargetAll, halt.OperationWithdraw, withdrawBlocked},
		{halt.TargetLimit, halt.OperationExecute, []string{}},
		{halt.TargetLimit, halt.OperationWithdraw, []string{}},
	}

	for i, c := range cases {
		println(ufmt.Sprintf("[SCENARIO] %d. halt %s/%s blocks [%s]", i+1, c.target, c.operation, strings.Join(c.blocked, ",")))
		h.SkipToNext(groupID)
		testing.SetRealm(h.AdminRealm)
		halt.SetHalted(cross(cur), c.target, c.operation, true)
		h.Ok(halt.IsHalted(c.target, c.operation), "switch on")

		blocked := map[string]bool{}
		for _, op := range c.blocked {
			blocked[op] = true
		}

		dcaHalted := c.target != halt.TargetLimit
		h.Eq(dcaHalted && c.operation == halt.OperationExecute, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
		h.Eq(dcaHalted && c.operation == halt.OperationWithdraw, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))

		// Rounds are hidden from keepers while execute or withdraw is halted.
		if blocked["execute"] {
			h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))
			h.Ok(strings.Contains(dca.GetExecutionQuote(groupID), `"executable":false`), "quote not executable")
		} else {
			h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
		}

		msg := "[GNOSWAP-ORDER-DCA-031] operation halted || operation(" + c.operation + ")"

		for _, op := range every {
			if blocked[op] {
				attemptBlocked(cur, op, msg)
				h.CheckAll()

				continue
			}

			runAllowed(cur, op)
		}

		println("[INFO] round", h.ModelGroup(groupID).Round, "active orders", h.ModelGroup(groupID).ActiveCount(),
			"escrow FOO", h.Escrow(h.FooPath), "BAR", h.Escrow(h.BarPath))

		testing.SetRealm(h.AdminRealm)
		halt.SetHalted(cross(cur), c.target, c.operation, false)
		h.Eq(`{"execute":false,"withdraw":false}`, halt.GetHaltedJSON(halt.TargetDCA))

		// Resume: the stalled round runs once, with exact amounts.
		if blocked["execute"] {
			h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
			before := h.ModelGroup(groupID).Round
			testing.SetRealm(h.KeeperRealm)
			h.Execute(0, cur, groupID)
			h.Eq(before+1, h.ModelGroup(groupID).Round)
			h.Aborts("[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
		}
	}

	println("[SCENARIO] 7. Settle everything after the halts")

	g := h.ModelGroup(groupID)
	testing.SetRealm(h.KeeperRealm)

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	h.ClaimGroupAll(0, cur, groupID, 0, 50)

	for _, o := range all {
		h.Ok(!h.OrderExists(o.ID), "settled")
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

func newOrder(cur realm) {
	user := users[nextUser%len(users)]
	testing.SetRealm(user)

	o := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(1000+nextUser*101), 6)
	owners[o.ID] = user
	all = append(all, o)
	nextUser++
}

// firstActive returns the oldest active order.
func firstActive() *h.Order {
	for _, o := range all {
		if o.Active {
			return o
		}
	}

	panic("no active order")
}

func attemptBlocked(cur realm, op string, msg string) {
	o := firstActive()

	switch op {
	case "create":
		testing.SetRealm(users[0])
		h.Fund(0, cur, h.FooPath, 2000)
		h.Aborts(msg, func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 2) })
	case "execute":
		testing.SetRealm(h.KeeperRealm)
		h.Aborts(msg, func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	case "claim":
		testing.SetRealm(owners[o.ID])
		h.Aborts(msg, func() { dca.Claim(cross(cur), o.ID) })
	case "cancel":
		testing.SetRealm(owners[o.ID])
		h.Aborts(msg, func() { dca.CancelOrder(cross(cur), o.ID) })
	case "claimGroup":
		testing.SetRealm(h.KeeperRealm)
		h.Aborts(msg, func() { dca.ClaimGroupOrders(cross(cur), groupID, 0, 10) })
	}
}

func runAllowed(cur realm, op string) {
	switch op {
	case "create":
		newOrder(cur)
	case "execute":
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)
	case "claim":
		o := firstActive()
		testing.SetRealm(owners[o.ID])
		h.Claim(0, cur, o)
	case "cancel":
		o := firstActive()
		testing.SetRealm(owners[o.ID])
		h.Cancel(0, cur, o)
	case "claimGroup":
		testing.SetRealm(h.KeeperRealm)
		h.ClaimGroupAll(0, cur, groupID, 0, 50)
	}
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=100
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-6 deposit=6000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6]
// [INFO] escrow FOO=6000 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=1101 rounds=1-6 deposit=6606 next=1234567920
// [INFO] log order=2 logs=[1-3 4-6]
// [INFO] escrow FOO=12606 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=1202 rounds=1-6 deposit=7212 next=1234567920
// [INFO] log order=3 logs=[1-3 4-6]
// [INFO] escrow FOO=19818 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=1303 rounds=1-6 deposit=7818 next=1234567920
// [INFO] log order=4 logs=[1-3 4-6]
// [INFO] escrow FOO=27636 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=4606 swapOut=4596 routerFee=6 executionFee=45 orderOut=4551 next=1234567980
// [INFO] escrow FOO=23030 BAR=4551 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 1. halt dca/execute blocks [create,execute]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(execute)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(execute)"
// [INFO] claim order=1 owner=user0 paid=988 claimedAmount=988 debtX128=336219073351539502219239652284406671805 status=active
// [INFO] log order=1 logs=[1-3 4-6]
// [INFO] escrow FOO=23030 BAR=3563 pendingExecutionFee=FOO:0,BAR:0
// [INFO] cancel order=1 owner=user0 refund=5000 paid=0 claimedAmount=988
// [INFO] escrow FOO=18030 BAR=3563 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=2 owner=user1 paid=1087 claimedAmount=1087 debtX128=336219073351539502219239652284406671805 status=active
// [INFO] log order=2 logs=[1-3 4-6]
// [INFO] pay order=3 owner=user2 paid=1187 claimedAmount=1187 debtX128=336219073351539502219239652284406671805 status=active
// [INFO] log order=3 logs=[1-3 4-6]
// [INFO] pay order=4 owner=user3 paid=1287 claimedAmount=1287 debtX128=336219073351539502219239652284406671805 status=active
// [INFO] log order=4 logs=[1-3 4-6]
// [INFO] escrow FOO=18030 BAR=2 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 1 active orders 3 escrow FOO 18030 BAR 2
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=3606 swapOut=3597 routerFee=5 executionFee=35 orderOut=3562 next=1234568040
// [INFO] escrow FOO=14424 BAR=3564 pendingExecutionFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 2. halt dca/withdraw blocks [execute,claim,cancel,claimGroup]
// [INFO] create order=5 owner=user4 group=FOO>BAR:60:0 amountPerExecution=1404 rounds=3-8 deposit=8424 next=1234568040
// [INFO] log order=5 logs=[3-5 6-8]
// [INFO] escrow FOO=22848 BAR=3564 pendingExecutionFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [INFO] round 2 active orders 4 escrow FOO 22848 BAR 3564
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=5010 swapOut=4995 routerFee=7 executionFee=49 orderOut=4946 next=1234568100
// [INFO] escrow FOO=17838 BAR=8510 pendingExecutionFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 3. halt all/execute blocks [create,execute]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(execute)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(execute)"
// [INFO] claim order=2 owner=user1 paid=2174 claimedAmount=3261 debtX128=1008284800175199200971290136829113633315 status=active
// [INFO] log order=2 logs=[4-6]
// [INFO] escrow FOO=17838 BAR=6336 pendingExecutionFee=FOO:0,BAR:0
// [INFO] cancel order=2 owner=user1 refund=3303 paid=0 claimedAmount=3261
// [INFO] escrow FOO=14535 BAR=6336 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=3 owner=user2 paid=2373 claimedAmount=3560 debtX128=1008284800175199200971290136829113633315 status=active
// [INFO] log order=3 logs=[4-6]
// [INFO] pay order=4 owner=user3 paid=2573 claimedAmount=3860 debtX128=1008284800175199200971290136829113633315 status=active
// [INFO] log order=4 logs=[4-6]
// [INFO] pay order=5 owner=user4 paid=1386 claimedAmount=1386 debtX128=1008284800175199200971290136829113633315 status=active
// [INFO] log order=5 logs=[3-5 6-8]
// [INFO] escrow FOO=14535 BAR=4 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 3 active orders 3 escrow FOO 14535 BAR 4
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=3909 swapOut=3897 routerFee=5 executionFee=38 orderOut=3859 next=1234568160
// [INFO] escrow FOO=10626 BAR=3863 pendingExecutionFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 4. halt all/withdraw blocks [execute,claim,cancel,claimGroup]
// [INFO] create order=6 owner=user5 group=FOO>BAR:60:0 amountPerExecution=1505 rounds=5-10 deposit=9030 next=1234568160
// [INFO] log order=6 logs=[5-7 8-10]
// [INFO] escrow FOO=19656 BAR=3863 pendingExecutionFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [INFO] round 4 active orders 4 escrow FOO 19656 BAR 3863
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=5414 swapOut=5394 routerFee=8 executionFee=53 orderOut=5341 next=1234568220
// [INFO] escrow FOO=14242 BAR=9204 pendingExecutionFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 5. halt limit/execute blocks []
// [INFO] create order=7 owner=user6 group=FOO>BAR:60:0 amountPerExecution=1606 rounds=6-11 deposit=9636 next=1234568220
// [INFO] log order=7 logs=[6-8 9-11]
// [INFO] escrow FOO=23878 BAR=9204 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=7020 swapOut=6991 routerFee=10 executionFee=69 orderOut=6922 next=1234568280
// [INFO] escrow FOO=16858 BAR=16126 pendingExecutionFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=3557 claimedAmount=7117 debtX128=2015440752117373618320419222091671906051 status=completed
// [INFO] escrow FOO=16858 BAR=12569 pendingExecutionFee=FOO:0,BAR:0
// [INFO] cancel order=4 owner=user3 refund=0 paid=3856 claimedAmount=7716
// [INFO] escrow FOO=16858 BAR=8713 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=5 owner=user4 paid=4155 claimedAmount=5541 debtX128=2015440752117373618320419222091671906051 status=active
// [INFO] log order=5 logs=[6-8]
// [INFO] pay order=6 owner=user5 paid=2968 claimedAmount=2968 debtX128=2015440752117373618320419222091671906051 status=active
// [INFO] log order=6 logs=[5-7 8-10]
// [INFO] pay order=7 owner=user6 paid=1583 claimedAmount=1583 debtX128=2015440752117373618320419222091671906051 status=active
// [INFO] log order=7 logs=[6-8 9-11]
// [INFO] escrow FOO=16858 BAR=7 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 6 active orders 3 escrow FOO 16858 BAR 7
// [SCENARIO] 6. halt limit/withdraw blocks []
// [INFO] create order=8 owner=user7 group=FOO>BAR:60:0 amountPerExecution=1707 rounds=7-12 deposit=10242 next=1234568280
// [INFO] log order=8 logs=[7-9 10-12]
// [INFO] escrow FOO=27100 BAR=7 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=7 executor=keeper amountIn=6222 swapOut=6193 routerFee=9 executionFee=61 orderOut=6132 next=1234568340
// [INFO] escrow FOO=20878 BAR=6139 pendingExecutionFee=FOO:0,BAR:0
// [INFO] claim order=5 owner=user4 paid=1383 claimedAmount=6924 debtX128=2350801001869735344125210783128573653503 status=active
// [INFO] log order=5 logs=[6-8]
// [INFO] escrow FOO=20878 BAR=4756 pendingExecutionFee=FOO:0,BAR:0
// [INFO] cancel order=5 owner=user4 refund=1404 paid=0 claimedAmount=6924
// [INFO] escrow FOO=19474 BAR=4756 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=6 owner=user5 paid=1483 claimedAmount=4451 debtX128=2350801001869735344125210783128573653503 status=active
// [INFO] log order=6 logs=[8-10]
// [INFO] pay order=7 owner=user6 paid=1582 claimedAmount=3165 debtX128=2350801001869735344125210783128573653503 status=active
// [INFO] log order=7 logs=[6-8 9-11]
// [INFO] pay order=8 owner=user7 paid=1682 claimedAmount=1682 debtX128=2350801001869735344125210783128573653503 status=active
// [INFO] log order=8 logs=[7-9 10-12]
// [INFO] escrow FOO=19474 BAR=9 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 7 active orders 3 escrow FOO 19474 BAR 9
// [SCENARIO] 7. Settle everything after the halts
// [INFO] round group=FOO>BAR:60:0 round=8 executor=keeper amountIn=4818 swapOut=4793 routerFee=7 executionFee=47 orderOut=4746 next=1234568400
// [INFO] escrow FOO=14656 BAR=4755 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=9 executor=keeper amountIn=4818 swapOut=4791 routerFee=7 executionFee=47 orderOut=4744 next=1234568460
// [INFO] escrow FOO=9838 BAR=9499 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=10 executor=keeper amountIn=4818 swapOut=4789 routerFee=7 executionFee=47 orderOut=4742 next=1234568520
// [INFO] escrow FOO=5020 BAR=14241 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=11 executor=keeper amountIn=3313 swapOut=3293 routerFee=4 executionFee=32 orderOut=3261 next=1234568580
// [INFO] escrow FOO=1707 BAR=17502 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=12 executor=keeper amountIn=1707 swapOut=1696 routerFee=2 executionFee=16 orderOut=1680 next=1234568640
// [INFO] escrow FOO=0 BAR=19182 pendingExecutionFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=6 owner=user5 paid=4445 claimedAmount=8896 debtX128=3355968840395844977170197792877209017852 status=completed
// [INFO] pay order=7 owner=user6 paid=6324 claimedAmount=9489 debtX128=3690910222384731282438554145076121223574 status=completed
// [INFO] pay order=8 owner=user7 paid=8402 claimedAmount=10084 debtX128=4025810267157535394107253231476455491439 status=completed
// [INFO] escrow FOO=0 BAR=11 pendingExecutionFee=FOO:0,BAR:0
// [INFO] total out 54486 paid 54475 dust 11
// [SCENARIO] done
