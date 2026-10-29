// PKGPATH: gno.land/r/demo/main

// DCA order - native coins attached to a call are rejected. With a ugnot
// send in the transaction, every state-changing DCA entry point panics with
// "handle native coin is not allowed" and nothing changes; without it the
// same calls succeed.

package main

import (
	"chain"
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice := h.User("alice")
	testing.SetRealm(alice)

	order := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 3)
	h.Fund(0, cur, h.FooPath, 2000)
	h.SkipToNext(groupID)

	println("[SCENARIO] 1. Every entry point rejects an attached ugnot send")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})

	msg := "handle native coin is not allowed"

	testing.SetRealm(alice)
	h.Aborts(msg, func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 2) })
	h.Aborts(msg, func() { dca.Claim(cross(cur), order.ID) })
	h.Aborts(msg, func() { dca.CancelOrder(cross(cur), order.ID) })
	testing.SetRealm(h.KeeperRealm)
	h.Aborts(msg, func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	h.Aborts(msg, func() { dca.ClaimGroupOrders(cross(cur), groupID, 0, 10) })
	testing.SetRealm(h.AdminRealm)
	h.Aborts(msg, func() { dca.SetExecutionFeeRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetOrderLimits(cross(cur), 1, 10) })
	h.Aborts(msg, func() { dca.AddAllowedInterval(cross(cur), 120) })
	h.Aborts(msg, func() { dca.RemoveAllowedInterval(cross(cur), h.Hour) })
	h.Aborts(msg, func() { dca.SetMinExecutionGapRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetMaxClaimBatchSize(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetSlotStep(cross(cur), h.Day, h.Day) })
	h.CheckAll()
	h.Eq(int64(15), h.Config().ExecutionFeeRate()) // the default, unchanged

	println("[SCENARIO] 2. Without the send the same calls go through")
	testing.SetOriginSend(nil)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Claim(0, cur, order)
	h.Cancel(0, cur, order)

	println("[SCENARIO] done")
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 1. Every entry point rejects an attached ugnot send
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [EXPECT] reverted with "handle native coin is not allowed"
// [SCENARIO] 2. Without the send the same calls go through
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 997
//     round   : 1, sold 1000 FOO, swap out 997 BAR, router fee 1 BAR, execution fee 1 BAR
//     orders  : receive 996 BAR, next round at 1234567980
//     escrow  : 2000 FOO, 996 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 995 BAR to alice, 995 BAR claimed in total, active
//     logs    : rounds 1-3
//     escrow  : 2000 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CancelOrder order #1 by alice
//     refund  : 2000 FOO
//     paid    : 0 BAR to alice, 995 BAR claimed in total, completed
//     escrow  : 0 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] done
