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
	h.Aborts(msg, func() { dca.SetCreationFeeRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetExecutionFeeRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetOrderLimits(cross(cur), 1, 10) })
	h.Aborts(msg, func() { dca.AddAllowedInterval(cross(cur), 120) })
	h.Aborts(msg, func() { dca.RemoveAllowedInterval(cross(cur), h.Hour) })
	h.Aborts(msg, func() { dca.SetMinExecutionGapRate(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetMaxClaimBatchSize(cross(cur), 1) })
	h.Aborts(msg, func() { dca.SetSlotStep(cross(cur), h.Day, h.Day) })
	h.Aborts(msg, func() { dca.WithdrawCreationFee(cross(cur), h.FooPath, h.AdminAddr, 1) })
	h.CheckAll()
	h.Eq(int64(0), h.Config().ProtocolFeeRate())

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
// [SCENARIO] 1. Every entry point rejects an attached ugnot send
// [SCENARIO] 2. Without the send the same calls go through
// [SCENARIO] done
