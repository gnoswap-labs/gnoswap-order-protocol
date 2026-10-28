// PKGPATH: gno.land/r/demo/main

// DCA order - one order is cancelled every round. Each cancel refunds
// exactly the input of the order's unexecuted rounds, pays its accrued
// output, lowers the group orderAmount by its amount, deletes its execution
// logs, and leaves the other orders' claimable output unchanged. The
// prepaid creation fee is kept.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetCreationFeeRate(0, cur, 30)
	h.SetExecutionFeeRate(0, cur, 10)
	h.SetProtocolFeeRate(0, cur, 150)

	println("[SCENARIO] 1. Seven 6-round orders; one is cancelled before any round")

	orders := []*h.Order{}
	users := []runtime.Realm{}

	for i := 0; i < 7; i++ {
		users = append(users, h.User(ufmt.Sprintf("user%d", i)))
		testing.SetRealm(users[i])
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(1200+i*311), 6))
	}

	g := h.ModelGroup(groupID)

	testing.SetRealm(users[0])

	refund, claimed := h.Cancel(0, cur, orders[0])
	h.Eq(orders[0].Ape*6, refund)
	h.Eq(int64(0), claimed)
	// The creation fee is not refunded: the owner gets back the input only.
	h.Eq(orders[0].Ape*6, h.BalanceOf(h.FooPath, orders[0].Owner))
	_, err := dca.GetExecutionLogs(orders[0].ID, 10)
	h.Ok(err != nil, "a cancelled order's logs are gone with it")
	println("[INFO] order", orders[0].ID, "refund", refund, "kept creation fee", (orders[0].Ape*6*30+h.BPS-1)/h.BPS)

	println("[SCENARIO] 2. Each round executes, then the next order is cancelled")

	for i := 1; i < 6; i++ {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)

		o := orders[i]
		others := map[uint64]int64{}

		for _, x := range orders {
			if x.Active && x.ID != o.ID {
				others[x.ID] = dca.GetClaimableAmount(x.ID)
			}
		}

		amountBefore := g.OrderAmount()
		wantRefund := o.Ape * int64(o.End-g.Round)
		wantClaim := o.Owed()

		testing.SetRealm(users[i])

		refund, claimed := h.Cancel(0, cur, o)
		h.Eq(wantRefund, refund)
		h.Eq(wantClaim, claimed)
		h.Eq(amountBefore-o.Ape, h.MustGroup(dca.GetGroup(groupID)).OrderAmount())

		for id, amount := range others {
			h.Eq(amount, dca.GetClaimableAmount(id))
		}

		println("[INFO] round", g.Round, "order", o.ID, "refund", refund, "claimed", claimed, "group orderAmount", g.OrderAmount())
	}

	println("[SCENARIO] 3. The last order runs to the end; cancelling it completes it with no refund")

	last := orders[6]

	testing.SetRealm(h.KeeperRealm)

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	testing.SetRealm(users[6])

	refund, claimed = h.Cancel(0, cur, last)
	h.Eq(int64(0), refund)
	h.Ok(claimed > 0, "the completed order is paid")
	h.Aborts("[GNOSWAP-ORDER-DCA-006]", func() { dca.CancelOrder(cross(cur), last.ID) })
	println("[INFO] order", last.ID, "refund", refund, "claimed", claimed, "pro-rata floor", last.FloorSum)

	println("[SCENARIO] 4. Escrow: only creation fees (FOO) and rounding dust (BAR) remain")
	h.Eq(h.CreationFees(h.FooPath), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	h.Ok(dust <= int64(len(orders)), "dust bounded")

	testing.SetRealm(h.AdminRealm)
	h.WithdrawAllCreationFees(0, cur)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust,
		"creation fees", h.WithdrawnCreationFees(h.FooPath))

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Seven 6-round orders; one is cancelled before any round
// [INFO] order 1 refund 7200 kept creation fee 22
// [SCENARIO] 2. Each round executes, then the next order is cancelled
// [INFO] round 1 order 2 refund 7555 claimed 1483 group orderAmount 12220
// [INFO] round 2 order 3 refund 7288 claimed 3574 group orderAmount 10398
// [INFO] round 3 order 4 refund 6399 claimed 6274 group orderAmount 8265
// [INFO] round 4 order 5 refund 4888 claimed 9581 group orderAmount 5821
// [INFO] round 5 order 6 refund 2755 claimed 13497 group orderAmount 3066
// [SCENARIO] 3. The last order runs to the end; cancelling it completes it with no refund
// [INFO] order 7 refund 0 claimed 18020 pro-rata floor 18018
// [SCENARIO] 4. Escrow: only creation fees (FOO) and rounding dust (BAR) remain
// [INFO] total out 52432 paid 52429 dust 3 creation fees 272
// [SCENARIO] done
