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
	h.SetExecutionFeeRate(0, cur, 30)
	h.SetProtocolFeeRate(0, cur, 100)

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
	cases := []struct {
		target, operation string
		blocked           []string
	}{
		{halt.TargetDCA, halt.OperationExecute, []string{"execute"}},
		{halt.TargetDCA, halt.OperationWithdraw, every},
		{halt.TargetAll, halt.OperationExecute, []string{"execute"}},
		{halt.TargetAll, halt.OperationWithdraw, every},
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
// [INFO] config executionFeeRate=30
// [INFO] config protocolFeeRate=100
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-6 deposit=6000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6]
// [INFO] escrow FOO=6000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=1101 rounds=1-6 deposit=6606 next=1234567920
// [INFO] log order=2 logs=[1-3 4-6]
// [INFO] escrow FOO=12606 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=1202 rounds=1-6 deposit=7212 next=1234567920
// [INFO] log order=3 logs=[1-3 4-6]
// [INFO] escrow FOO=19818 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=1303 rounds=1-6 deposit=7818 next=1234567920
// [INFO] log order=4 logs=[1-3 4-6]
// [INFO] escrow FOO=27636 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=4606 swapOut=4596 routerFee=6 executionFee=13 protocolFee=45 orderOut=4538 next=1234567980
// [INFO] escrow FOO=23030 BAR=4538 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 1. halt dca/execute blocks [execute]
// [INFO] create order=5 owner=user4 group=FOO>BAR:60:0 amountPerExecution=1404 rounds=2-7 deposit=8424 next=1234567980
// [INFO] log order=5 logs=[2-4 5-7]
// [INFO] escrow FOO=31454 BAR=4538 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(execute)"
// [INFO] claim order=1 owner=user0 paid=985 claimedAmount=985 debtX128=335258658507863384106989571976848489706 status=active
// [INFO] log order=1 logs=[1-3 4-6]
// [INFO] escrow FOO=31454 BAR=3553 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=1 owner=user0 refund=5000 paid=0 claimedAmount=985
// [INFO] escrow FOO=26454 BAR=3553 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=4 claimed=3 next=0
// [INFO] pay order=2 owner=user1 paid=1084 claimedAmount=1084 debtX128=335258658507863384106989571976848489706 status=active
// [INFO] log order=2 logs=[1-3 4-6]
// [INFO] pay order=3 owner=user2 paid=1184 claimedAmount=1184 debtX128=335258658507863384106989571976848489706 status=active
// [INFO] log order=3 logs=[1-3 4-6]
// [INFO] pay order=4 owner=user3 paid=1283 claimedAmount=1283 debtX128=335258658507863384106989571976848489706 status=active
// [INFO] log order=4 logs=[1-3 4-6]
// [INFO] log order=5 logs=[2-4 5-7]
// [INFO] escrow FOO=26454 BAR=2 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 1 active orders 4 escrow FOO 26454 BAR 2
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=5010 swapOut=4997 routerFee=7 executionFee=14 protocolFee=49 orderOut=4934 next=1234568040
// [INFO] escrow FOO=21444 BAR=4936 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 2. halt dca/withdraw blocks [create,execute,claim,cancel,claimGroup]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [INFO] round 2 active orders 4 escrow FOO 21444 BAR 4936
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=5010 swapOut=4995 routerFee=7 executionFee=14 protocolFee=49 orderOut=4932 next=1234568100
// [INFO] escrow FOO=16434 BAR=9868 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 3. halt all/execute blocks [execute]
// [INFO] create order=6 owner=user5 group=FOO>BAR:60:0 amountPerExecution=1505 rounds=4-9 deposit=9030 next=1234568100
// [INFO] log order=6 logs=[4-6 7-9]
// [INFO] escrow FOO=25464 BAR=9868 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(execute)"
// [INFO] claim order=2 owner=user1 paid=2168 claimedAmount=3252 debtX128=1005363615003268350280573180144877466596 status=active
// [INFO] log order=2 logs=[4-6]
// [INFO] escrow FOO=25464 BAR=7700 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=2 owner=user1 refund=3303 paid=0 claimedAmount=3252
// [INFO] escrow FOO=22161 BAR=7700 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=4 claimed=3 next=0
// [INFO] pay order=3 owner=user2 paid=2367 claimedAmount=3551 debtX128=1005363615003268350280573180144877466596 status=active
// [INFO] log order=3 logs=[4-6]
// [INFO] pay order=4 owner=user3 paid=2565 claimedAmount=3848 debtX128=1005363615003268350280573180144877466596 status=active
// [INFO] log order=4 logs=[4-6]
// [INFO] pay order=5 owner=user4 paid=2764 claimedAmount=2764 debtX128=1005363615003268350280573180144877466596 status=active
// [INFO] log order=5 logs=[2-4 5-7]
// [INFO] log order=6 logs=[4-6 7-9]
// [INFO] escrow FOO=22161 BAR=4 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 3 active orders 4 escrow FOO 22161 BAR 4
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=5414 swapOut=5395 routerFee=8 executionFee=16 protocolFee=53 orderOut=5326 next=1234568160
// [INFO] escrow FOO=16747 BAR=5330 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 4. halt all/withdraw blocks [create,execute,claim,cancel,claimGroup]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-031] operation halted || operation(withdraw)"
// [INFO] round 4 active orders 4 escrow FOO 16747 BAR 5330
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=5414 swapOut=5393 routerFee=8 executionFee=16 protocolFee=53 orderOut=5324 next=1234568220
// [INFO] escrow FOO=11333 BAR=10654 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
// [SCENARIO] 5. halt limit/execute blocks []
// [INFO] create order=7 owner=user6 group=FOO>BAR:60:0 amountPerExecution=1606 rounds=6-11 deposit=9636 next=1234568220
// [INFO] log order=7 logs=[6-8 9-11]
// [INFO] escrow FOO=20969 BAR=10654 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=7020 swapOut=6990 routerFee=10 executionFee=20 protocolFee=69 orderOut=6901 next=1234568280
// [INFO] escrow FOO=13949 BAR=17555 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=3546 claimedAmount=7097 debtX128=2009254686556794822983751874443070153547 status=completed
// [INFO] escrow FOO=13949 BAR=14009 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=4 owner=user3 refund=0 paid=3844 claimedAmount=7692
// [INFO] escrow FOO=13949 BAR=10165 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=5 owner=user4 paid=4142 claimedAmount=6906 debtX128=2009254686556794822983751874443070153547 status=active
// [INFO] log order=5 logs=[5-7]
// [INFO] pay order=6 owner=user5 paid=4440 claimedAmount=4440 debtX128=2009254686556794822983751874443070153547 status=active
// [INFO] log order=6 logs=[7-9]
// [INFO] pay order=7 owner=user6 paid=1578 claimedAmount=1578 debtX128=2009254686556794822983751874443070153547 status=active
// [INFO] log order=7 logs=[6-8 9-11]
// [INFO] escrow FOO=13949 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 6 active orders 3 escrow FOO 13949 BAR 5
// [SCENARIO] 6. halt limit/withdraw blocks []
// [INFO] create order=8 owner=user7 group=FOO>BAR:60:0 amountPerExecution=1707 rounds=7-12 deposit=10242 next=1234568280
// [INFO] log order=8 logs=[7-9 10-12]
// [INFO] escrow FOO=24191 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=7 executor=keeper amountIn=6222 swapOut=6191 routerFee=9 executionFee=18 protocolFee=61 orderOut=6112 next=1234568340
// [INFO] escrow FOO=17969 BAR=6117 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=5 owner=user4 paid=1379 claimedAmount=8285 debtX128=2343521132493917273753302758503334908998 status=completed
// [INFO] escrow FOO=17969 BAR=4738 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=6 owner=user5 refund=3010 paid=1478 claimedAmount=5918
// [INFO] escrow FOO=14959 BAR=3260 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=2 claimed=2 next=0
// [INFO] pay order=7 owner=user6 paid=1577 claimedAmount=3155 debtX128=2343521132493917273753302758503334908998 status=active
// [INFO] log order=7 logs=[6-8 9-11]
// [INFO] pay order=8 owner=user7 paid=1676 claimedAmount=1676 debtX128=2343521132493917273753302758503334908998 status=active
// [INFO] log order=8 logs=[7-9 10-12]
// [INFO] escrow FOO=14959 BAR=7 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 7 active orders 2 escrow FOO 14959 BAR 7
// [SCENARIO] 7. Settle everything after the halts
// [INFO] round group=FOO>BAR:60:0 round=8 executor=keeper amountIn=3313 swapOut=3296 routerFee=4 executionFee=9 protocolFee=32 orderOut=3255 next=1234568400
// [INFO] escrow FOO=11646 BAR=3262 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=9 executor=keeper amountIn=3313 swapOut=3295 routerFee=4 executionFee=9 protocolFee=32 orderOut=3254 next=1234568460
// [INFO] escrow FOO=8333 BAR=6516 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=10 executor=keeper amountIn=3313 swapOut=3294 routerFee=4 executionFee=9 protocolFee=32 orderOut=3253 next=1234568520
// [INFO] escrow FOO=5020 BAR=9769 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=11 executor=keeper amountIn=3313 swapOut=3293 routerFee=4 executionFee=9 protocolFee=32 orderOut=3252 next=1234568580
// [INFO] escrow FOO=1707 BAR=13021 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=12 executor=keeper amountIn=1707 swapOut=1696 routerFee=2 executionFee=5 protocolFee=16 orderOut=1675 next=1234568640
// [INFO] escrow FOO=0 BAR=14696 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=2 claimed=2 next=0
// [INFO] pay order=7 owner=user6 paid=6308 claimedAmount=9463 debtX128=3680205322988663172791140712356951420885 status=completed
// [INFO] pay order=8 owner=user7 paid=8380 claimedAmount=10056 debtX128=4014108641437738700794159146714427551048 status=completed
// [INFO] escrow FOO=0 BAR=8 pendingProtocolFee=FOO:0,BAR:0
// [INFO] total out 52756 paid 52748 dust 8
// [SCENARIO] done
