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
	h.Aborts(msg, func() { dca.SetProtocolFeeRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetExecutionFeeRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetOrderLimits(cross(cur), 1, 10) })
	h.Aborts(msg, func() { dca.AddAllowedInterval(cross(cur), 120) })
	h.Aborts(msg, func() { dca.RemoveAllowedInterval(cross(cur), h.Hour) })
	h.Aborts(msg, func() { dca.SetMinExecutionGapRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetMaxClaimBatchSize(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetSlotStep(cross(cur), h.Day, h.Day) })
	h.CheckAll()
	h.Eq(int64(15), h.Config().ProtocolFeeRate()) // the default, unchanged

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
// [INFO] keeper granted=keeper
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-3 deposit=3000 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=3000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 1. Every entry point rejects an attached ugnot send
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [EXPECT] abort contains="handle native coin is not allowed"
// [SCENARIO] 2. Without the send the same calls go through
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234567980
// [INFO] escrow FOO=2000 BAR=995 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=994 claimedAmount=994 debtX128=338580955086333771146057734394609370398 status=active
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=2000 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=1 owner=alice refund=2000 paid=0 claimedAmount=994
// [INFO] escrow FOO=0 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] done
