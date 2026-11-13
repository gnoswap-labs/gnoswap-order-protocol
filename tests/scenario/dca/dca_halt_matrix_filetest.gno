// PKGPATH: gno.land/r/demo/main

// DCA order - halt switches for targets dca and all, operations execute and
// withdraw. ExecuteGroup and withdrawals are rejected under either relevant
// halt, while CreateOrder remains allowed under withdraw halts; the limit
// target has no effect. Lifting an execution halt resumes the stalled round.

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

// haltCase is a halt switch and the DCA entry points it blocks.
type haltCase struct {
	target, operation string
	blocked           []string
}

var (
	every               = []string{"create", "execute", "claim", "cancel", "claimGroup"}
	withdrawHaltBlocked = []string{"execute", "claim", "cancel", "claimGroup"}

	// Execute halts stop rounds and new orders; withdraw halts stop rounds
	// and withdrawals, but still allow new orders.
	cases = []haltCase{
		{halt.TargetDCA, halt.OperationExecute, []string{"create", "execute"}},
		{halt.TargetDCA, halt.OperationWithdraw, withdrawHaltBlocked},
		{halt.TargetAll, halt.OperationExecute, []string{"create", "execute"}},
		{halt.TargetAll, halt.OperationWithdraw, withdrawHaltBlocked},
		{halt.TargetLimit, halt.OperationExecute, []string{}},
		{halt.TargetLimit, halt.OperationWithdraw, []string{}},
	}
)

func main(cur realm) {
	setup(cur)

	for i, c := range cases {
		runHaltCase(cur, i+1, c)
	}

	settleAfterHalts(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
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
	println()
}

// setHalted switches a halt as admin and prints the DCA switches.
func setHalted(cur realm, target string, operation string, halted bool) {
	testing.SetRealm(h.AdminRealm)
	halt.SetHalted(cross(cur), target, operation, halted)
	h.Info(ufmt.Sprintf("SetHalted %s/%s %t by admin", target, operation, halted))
	h.Detail("dca", halt.GetHaltedJSON(halt.TargetDCA))
}

// runHaltCase checks every DCA entry point under one halt switch,
// then lifts it.
func runHaltCase(cur realm, n int, c haltCase) {
	println(ufmt.Sprintf("[SCENARIO] %d. halt %s/%s blocks [%s]", n, c.target, c.operation, strings.Join(c.blocked, ",")))
	h.SkipToNext(groupID)
	setHalted(cur, c.target, c.operation, true)
	h.Ok(halt.IsHalted(c.target, c.operation), "switch on")

	blocked := map[string]bool{}
	for _, op := range c.blocked {
		blocked[op] = true
	}

	dcaHalted := c.target != halt.TargetLimit
	h.Eq(dcaHalted && c.operation == halt.OperationExecute, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(dcaHalted && c.operation == halt.OperationWithdraw, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))

	// Rounds are hidden from keepers while execution is halted.
	if blocked["execute"] {
		h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))
		h.Ok(strings.Contains(dca.GetExecutionQuote(groupID), `"executable":false`), "quote not executable")
		h.Info("GetExecutableGroups: none; GetExecutionQuote reports executable false")
	} else {
		h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
		h.Info("GetExecutableGroups: " + h.Label(groupID) + " is due")
	}

	msg := "[GNOSWAP-ORDER-DCA-021] operation halted || operation(" + c.operation + ")"

	for _, op := range every {
		if blocked[op] {
			attemptBlocked(cur, op, msg)
			h.CheckAll()

			continue
		}

		runAllowed(cur, op)
	}

	h.Info(ufmt.Sprintf("Group state: round %d, %d active orders, escrow %d FOO / %d BAR",
		h.ModelGroup(groupID).Round, h.ModelGroup(groupID).ActiveCount(), h.Escrow(h.FooPath), h.Escrow(h.BarPath)))

	setHalted(cur, c.target, c.operation, false)
	h.Eq(`{"execute":false,"withdraw":false}`, halt.GetHaltedJSON(halt.TargetDCA))

	// Resume: the stalled round runs once, with exact amounts.
	if blocked["execute"] {
		h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10)))
		h.Info("GetExecutableGroups: " + h.Label(groupID) + " is due again")

		before := h.ModelGroup(groupID).Round
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)
		h.Eq(before+1, h.ModelGroup(groupID).Round)
		h.Info("ExecuteGroup " + h.Label(groupID) + " by keeper")
		h.Detail("input", "expectedAmountIn 0, amountOutMin 0")
		h.Aborts("[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	}

	println()
}

func settleAfterHalts(cur realm) {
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
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow",
		g.TotalOut, h.TotalPaid(h.BarPath), h.Escrow(h.BarPath)))

	println()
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
		h.Info("CreateOrder by user0")
		h.Detail("input", "FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds")
		h.Aborts(msg, func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 2) })
	case "execute":
		testing.SetRealm(h.KeeperRealm)
		h.Info("ExecuteGroup " + h.Label(groupID) + " by keeper")
		h.Detail("input", "expectedAmountIn 0, amountOutMin 0")
		h.Aborts(msg, func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	case "claim":
		testing.SetRealm(owners[o.ID])
		h.Info(ufmt.Sprintf("Claim order #%d by %s", o.ID, h.Name(o.Owner)))
		h.Aborts(msg, func() { dca.Claim(cross(cur), o.ID) })
	case "cancel":
		testing.SetRealm(owners[o.ID])
		h.Info(ufmt.Sprintf("CancelOrder order #%d by %s", o.ID, h.Name(o.Owner)))
		h.Aborts(msg, func() { dca.CancelOrder(cross(cur), o.ID) })
	case "claimGroup":
		testing.SetRealm(h.KeeperRealm)
		h.Info("ClaimGroupOrders " + h.Label(groupID) + " by keeper")
		h.Detail("input", "startAfterID 0, maxCount 10")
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
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 100 bps
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 6 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-6, deposit 6000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 6000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1101 FOO per round, 6 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-6, deposit 6606 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 12606 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1202 FOO per round, 6 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-6, deposit 7212 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 19818 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1303 FOO per round, 6 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 1-6, deposit 7818 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 27636 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4606, amountOutMin 4602
//     round   : 1, sold 4606 FOO, swap out 4602 BAR, execution fee 46 BAR
//     orders  : receive 4556 BAR, next round at 1234567980
//     escrow  : 23030 FOO, 4556 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. halt dca/execute blocks [create,execute]
// [INFO] SetHalted dca/execute true by admin
//     dca     : {"execute":true,"withdraw":false}
// [INFO] GetExecutableGroups: none; GetExecutionQuote reports executable false
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(execute)"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(execute)"
// [INFO] Claim order #1 by user0
//     paid    : 989 BAR to user0, 989 BAR claimed in total, active
//     logs    : rounds 1-3, 4-6
//     escrow  : 23030 FOO, 3567 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #1 by user0
//     refund  : 5000 FOO
//     paid    : 0 BAR to user0, 989 BAR claimed in total, completed
//     escrow  : 18030 FOO, 3567 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 3, claimed 3, next cursor 0
//     order #2: 1089 BAR to user1, 1089 BAR claimed in total, active, logs rounds 1-3, 4-6
//     order #3: 1188 BAR to user2, 1188 BAR claimed in total, active, logs rounds 1-3, 4-6
//     order #4: 1288 BAR to user3, 1288 BAR claimed in total, active, logs rounds 1-3, 4-6
//     escrow  : 18030 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Group state: round 1, 3 active orders, escrow 18030 FOO / 2 BAR
// [INFO] SetHalted dca/execute false by admin
//     dca     : {"execute":false,"withdraw":false}
// [INFO] GetExecutableGroups: FOO>BAR:60:0 is due again
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3606, amountOutMin 3602
//     round   : 2, sold 3606 FOO, swap out 3602 BAR, execution fee 36 BAR
//     orders  : receive 3566 BAR, next round at 1234568040
//     escrow  : 14424 FOO, 3568 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 2. halt dca/withdraw blocks [execute,claim,cancel,claimGroup]
// [INFO] SetHalted dca/withdraw true by admin
//     dca     : {"execute":false,"withdraw":true}
// [INFO] GetExecutableGroups: none; GetExecutionQuote reports executable false
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1404 FOO per round, 6 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 3-8, deposit 8424 FOO, next round at 1234568040
//     logs    : rounds 3-5, 6-8
//     escrow  : 22848 FOO, 3568 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] Claim order #2 by user1
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] CancelOrder order #2 by user1
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] Group state: round 2, 4 active orders, escrow 22848 FOO / 3568 BAR
// [INFO] SetHalted dca/withdraw false by admin
//     dca     : {"execute":false,"withdraw":false}
// [INFO] GetExecutableGroups: FOO>BAR:60:0 is due again
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 5010, amountOutMin 5002
//     round   : 3, sold 5010 FOO, swap out 5002 BAR, execution fee 50 BAR
//     orders  : receive 4952 BAR, next round at 1234568100
//     escrow  : 17838 FOO, 8520 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 3. halt all/execute blocks [create,execute]
// [INFO] SetHalted all/execute true by admin
//     dca     : {"execute":true,"withdraw":false}
// [INFO] GetExecutableGroups: none; GetExecutionQuote reports executable false
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(execute)"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(execute)"
// [INFO] Claim order #2 by user1
//     paid    : 2177 BAR to user1, 3266 BAR claimed in total, active
//     logs    : rounds 4-6
//     escrow  : 17838 FOO, 6343 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #2 by user1
//     refund  : 3303 FOO
//     paid    : 0 BAR to user1, 3266 BAR claimed in total, completed
//     escrow  : 14535 FOO, 6343 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 3, claimed 3, next cursor 0
//     order #3: 2376 BAR to user2, 3564 BAR claimed in total, active, logs rounds 4-6
//     order #4: 2576 BAR to user3, 3864 BAR claimed in total, active, logs rounds 4-6
//     order #5: 1387 BAR to user4, 1387 BAR claimed in total, active, logs rounds 3-5, 6-8
//     escrow  : 14535 FOO, 4 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Group state: round 3, 3 active orders, escrow 14535 FOO / 4 BAR
// [INFO] SetHalted all/execute false by admin
//     dca     : {"execute":false,"withdraw":false}
// [INFO] GetExecutableGroups: FOO>BAR:60:0 is due again
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3909, amountOutMin 3902
//     round   : 4, sold 3909 FOO, swap out 3902 BAR, execution fee 39 BAR
//     orders  : receive 3863 BAR, next round at 1234568160
//     escrow  : 10626 FOO, 3867 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 4. halt all/withdraw blocks [execute,claim,cancel,claimGroup]
// [INFO] SetHalted all/withdraw true by admin
//     dca     : {"execute":false,"withdraw":true}
// [INFO] GetExecutableGroups: none; GetExecutionQuote reports executable false
// [INFO] CreateOrder by user5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1505 FOO per round, 6 rounds
//     order   : #6 in FOO>BAR:60:0, rounds 5-10, deposit 9030 FOO, next round at 1234568160
//     logs    : rounds 5-7, 8-10
//     escrow  : 19656 FOO, 3867 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] Claim order #3 by user2
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] CancelOrder order #3 by user2
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 10
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-021] operation halted || operation(withdraw)"
// [INFO] Group state: round 4, 4 active orders, escrow 19656 FOO / 3867 BAR
// [INFO] SetHalted all/withdraw false by admin
//     dca     : {"execute":false,"withdraw":false}
// [INFO] GetExecutableGroups: FOO>BAR:60:0 is due again
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 5414, amountOutMin 5402
//     round   : 5, sold 5414 FOO, swap out 5402 BAR, execution fee 54 BAR
//     orders  : receive 5348 BAR, next round at 1234568220
//     escrow  : 14242 FOO, 9215 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 5. halt limit/execute blocks []
// [INFO] SetHalted limit/execute true by admin
//     dca     : {"execute":false,"withdraw":false}
// [INFO] GetExecutableGroups: FOO>BAR:60:0 is due
// [INFO] CreateOrder by user6
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1606 FOO per round, 6 rounds
//     order   : #7 in FOO>BAR:60:0, rounds 6-11, deposit 9636 FOO, next round at 1234568220
//     logs    : rounds 6-8, 9-11
//     escrow  : 23878 FOO, 9215 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 7020, amountOutMin 7001
//     round   : 6, sold 7020 FOO, swap out 7001 BAR, execution fee 70 BAR
//     orders  : receive 6931 BAR, next round at 1234568280
//     escrow  : 16858 FOO, 16146 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 3561 BAR to user2, 7125 BAR claimed in total, completed
//     escrow  : 16858 FOO, 12585 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #4 by user3
//     refund  : 0 FOO
//     paid    : 3861 BAR to user3, 7725 BAR claimed in total, completed
//     escrow  : 16858 FOO, 8724 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 3, claimed 3, next cursor 0
//     order #5: 4160 BAR to user4, 5547 BAR claimed in total, active, logs rounds 6-8
//     order #6: 2972 BAR to user5, 2972 BAR claimed in total, active, logs rounds 5-7, 8-10
//     order #7: 1585 BAR to user6, 1585 BAR claimed in total, active, logs rounds 6-8, 9-11
//     escrow  : 16858 FOO, 7 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Group state: round 6, 3 active orders, escrow 16858 FOO / 7 BAR
// [INFO] SetHalted limit/execute false by admin
//     dca     : {"execute":false,"withdraw":false}
//
// [SCENARIO] 6. halt limit/withdraw blocks []
// [INFO] SetHalted limit/withdraw true by admin
//     dca     : {"execute":false,"withdraw":false}
// [INFO] GetExecutableGroups: FOO>BAR:60:0 is due
// [INFO] CreateOrder by user7
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1707 FOO per round, 6 rounds
//     order   : #8 in FOO>BAR:60:0, rounds 7-12, deposit 10242 FOO, next round at 1234568280
//     logs    : rounds 7-9, 10-12
//     escrow  : 27100 FOO, 7 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 6222, amountOutMin 6202
//     round   : 7, sold 6222 FOO, swap out 6202 BAR, execution fee 62 BAR
//     orders  : receive 6140 BAR, next round at 1234568340
//     escrow  : 20878 FOO, 6147 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #5 by user4
//     paid    : 1385 BAR to user4, 6932 BAR claimed in total, active
//     logs    : rounds 6-8
//     escrow  : 20878 FOO, 4762 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #5 by user4
//     refund  : 1404 FOO
//     paid    : 0 BAR to user4, 6932 BAR claimed in total, completed
//     escrow  : 19474 FOO, 4762 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 3, claimed 3, next cursor 0
//     order #6: 1485 BAR to user5, 4457 BAR claimed in total, active, logs rounds 8-10
//     order #7: 1584 BAR to user6, 3169 BAR claimed in total, active, logs rounds 6-8, 9-11
//     order #8: 1684 BAR to user7, 1684 BAR claimed in total, active, logs rounds 7-9, 10-12
//     escrow  : 19474 FOO, 9 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Group state: round 7, 3 active orders, escrow 19474 FOO / 9 BAR
// [INFO] SetHalted limit/withdraw false by admin
//     dca     : {"execute":false,"withdraw":false}
//
// [SCENARIO] 7. Settle everything after the halts
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4818, amountOutMin 4800
//     round   : 8, sold 4818 FOO, swap out 4800 BAR, execution fee 48 BAR
//     orders  : receive 4752 BAR, next round at 1234568400
//     escrow  : 14656 FOO, 4761 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4818, amountOutMin 4798
//     round   : 9, sold 4818 FOO, swap out 4798 BAR, execution fee 47 BAR
//     orders  : receive 4751 BAR, next round at 1234568460
//     escrow  : 9838 FOO, 9512 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4818, amountOutMin 4796
//     round   : 10, sold 4818 FOO, swap out 4796 BAR, execution fee 47 BAR
//     orders  : receive 4749 BAR, next round at 1234568520
//     escrow  : 5020 FOO, 14261 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3313, amountOutMin 3297
//     round   : 11, sold 3313 FOO, swap out 3297 BAR, execution fee 32 BAR
//     orders  : receive 3265 BAR, next round at 1234568580
//     escrow  : 1707 FOO, 17526 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1707, amountOutMin 1698
//     round   : 12, sold 1707 FOO, swap out 1698 BAR, execution fee 16 BAR
//     orders  : receive 1682 BAR, next round at 1234568640
//     escrow  : 0 FOO, 19208 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 3, claimed 3, next cursor 0
//     order #6: 4451 BAR to user5, 8908 BAR claimed in total, completed
//     order #7: 6333 BAR to user6, 9502 BAR claimed in total, completed
//     order #8: 8413 BAR to user7, 10097 BAR claimed in total, completed
//     escrow  : 0 FOO, 11 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: orders received 54555 BAR, owners were paid 54544 BAR, 11 BAR dust stays in escrow
//
// [SCENARIO] done
