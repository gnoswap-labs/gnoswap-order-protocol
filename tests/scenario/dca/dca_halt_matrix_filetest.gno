// PKGPATH: gno.land/r/demo/main

// DCA order - order halt switches (gno.land/r/gnoswap/order/halt) for
// targets dca and all, operations execute and withdraw. For each switch
// every DCA entry point (CreateOrder, ExecuteGroup, Claim, CancelOrder,
// ClaimGroupOrders, WithdrawCreationFee) is either rejected with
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
	h.SetCreationFeeRate(0, cur, 100)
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

	every := []string{"create", "execute", "claim", "cancel", "claimGroup", "withdrawFee"}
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

	testing.SetRealm(h.AdminRealm)
	h.WithdrawAllCreationFees(0, cur)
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
	case "withdrawFee":
		testing.SetRealm(h.AdminRealm)
		h.Aborts(msg, func() { dca.WithdrawCreationFee(cross(cur), h.FooPath, h.AdminAddr, 1) })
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
	case "withdrawFee":
		testing.SetRealm(h.AdminRealm)
		h.WithdrawCreationFee(0, cur, h.FooPath, h.AdminAddr, 7)
	}
}

// Output:
// [SCENARIO] 1. halt dca/execute blocks [execute]
// [INFO] round 1 active orders 4 escrow FOO 26811 BAR 2
// [SCENARIO] 2. halt dca/withdraw blocks [create,execute,claim,cancel,claimGroup,withdrawFee]
// [INFO] round 2 active orders 4 escrow FOO 21801 BAR 4935
// [SCENARIO] 3. halt all/execute blocks [execute]
// [INFO] round 3 active orders 4 escrow FOO 22602 BAR 4
// [SCENARIO] 4. halt all/withdraw blocks [create,execute,claim,cancel,claimGroup,withdrawFee]
// [INFO] round 4 active orders 4 escrow FOO 17188 BAR 5330
// [SCENARIO] 5. halt limit/execute blocks []
// [INFO] round 6 active orders 3 escrow FOO 14480 BAR 8
// [SCENARIO] 6. halt limit/withdraw blocks []
// [INFO] round 7 active orders 2 escrow FOO 15586 BAR 10
// [SCENARIO] 7. Settle everything after the halts
// [INFO] total out 52754 paid 52743 dust 11
// [SCENARIO] done
