// PKGPATH: gno.land/r/demo/main

// DCA order - native coins attached to a call are rejected. With a ugnot
// send in the transaction, every state-changing DCA entry point panics with
// "handle native coin is not allowed" and nothing changes; without it the
// same calls succeed.

package main

import (
	"chain"
	"chain/runtime"
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice runtime.Realm
	order *h.Order
)

func main(cur realm) {
	setup(cur)
	rejectAttachedUgnot(cur)
	acceptCallsWithoutTheSend(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	alice = h.User("alice")
	testing.SetRealm(alice)

	order = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 3)
	h.Fund(0, cur, h.FooPath, 2000)
	h.SkipToNext(groupID)
	println()
}

func rejectAttachedUgnot(cur realm) {
	println("[SCENARIO] 1. Every entry point rejects an attached ugnot send")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	h.Info("Transaction sends 1 ugnot")

	msg := "handle native coin is not allowed"

	testing.SetRealm(alice)
	h.Info("CreateOrder by alice: 1000 FOO per round, 2 rounds")
	h.Aborts(msg, func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 1000, 2) })
	h.Info("Claim order #1 by alice")
	h.Aborts(msg, func() { dca.Claim(cross(cur), order.ID) })
	h.Info("CancelOrder order #1 by alice")
	h.Aborts(msg, func() { dca.CancelOrder(cross(cur), order.ID) })
	testing.SetRealm(h.KeeperRealm)
	h.Info("ExecuteGroup FOO>BAR:60:0 by keeper")
	h.Aborts(msg, func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	h.Info("ClaimGroupOrders FOO>BAR:60:0 by keeper: startAfterID 0, maxCount 10")
	h.Aborts(msg, func() { dca.ClaimGroupOrders(cross(cur), groupID, 0, 10) })
	testing.SetRealm(h.AdminRealm)
	h.Info("SetExecutionFeeRate 1 bps by admin")
	h.Aborts(msg, func() { dca.SetExecutionFeeRate(cross(cur), 1) })
	h.Info("SetOrderLimits by admin: minAmountPerExecution 1, maxExecutionCount 10")
	h.Aborts(msg, func() { dca.SetOrderLimits(cross(cur), 1, 10) })
	h.Info("AddAllowedInterval 120s by admin")
	h.Aborts(msg, func() { dca.AddAllowedInterval(cross(cur), 120) })
	h.Info("RemoveAllowedInterval 3600s by admin")
	h.Aborts(msg, func() { dca.RemoveAllowedInterval(cross(cur), h.Hour) })
	h.Info("SetMinExecutionGapRate 1 bps by admin")
	h.Aborts(msg, func() { dca.SetMinExecutionGapRate(cross(cur), 1) })
	h.Info("SetMaxClaimBatchSize 1 by admin")
	h.Aborts(msg, func() { dca.SetMaxClaimBatchSize(cross(cur), 1) })
	h.Info("SetSlotStep by admin: interval 86400s, step 86400s")
	h.Aborts(msg, func() { dca.SetSlotStep(cross(cur), h.Day, h.Day) })
	h.CheckAll()
	h.Eq(int64(15), h.Config().ExecutionFeeRate()) // the default, unchanged
	h.Info("State and config unchanged: execution fee rate stays 15 bps")
	println()
}

func acceptCallsWithoutTheSend(cur realm) {
	println("[SCENARIO] 2. Without the send the same calls go through")
	testing.SetOriginSend(nil)
	h.Info("Transaction sends no coins")
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Claim(0, cur, order)
	h.Cancel(0, cur, order)
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 1. Every entry point rejects an attached ugnot send
// [INFO] Transaction sends 1 ugnot
// [INFO] CreateOrder by alice: 1000 FOO per round, 2 rounds
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] Claim order #1 by alice
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] CancelOrder order #1 by alice
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper: startAfterID 0, maxCount 10
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] SetExecutionFeeRate 1 bps by admin
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] SetOrderLimits by admin: minAmountPerExecution 1, maxExecutionCount 10
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] AddAllowedInterval 120s by admin
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] RemoveAllowedInterval 3600s by admin
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] SetMinExecutionGapRate 1 bps by admin
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] SetMaxClaimBatchSize 1 by admin
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] SetSlotStep by admin: interval 86400s, step 86400s
// [EXPECT] reverted with "handle native coin is not allowed"
// [INFO] State and config unchanged: execution fee rate stays 15 bps
//
// [SCENARIO] 2. Without the send the same calls go through
// [INFO] Transaction sends no coins
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 998
//     round   : 1, sold 1000 FOO, swap out 998 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 998 BAR before their execution fees, next round at 1234567980
//     escrow  : 2000 FOO, 998 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by alice
//     paid    : 996 BAR to alice, 996 BAR claimed in total, execution fee 1 BAR at 15 bps, active
//     logs    : rounds 1-3
//     escrow  : 2000 FOO, 2 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] CancelOrder order #1 by alice
//     refund  : 2000 FOO
//     paid    : 0 BAR to alice, 996 BAR claimed in total, execution fee 1 BAR at 15 bps, completed
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 1 BAR
//
// [SCENARIO] done
