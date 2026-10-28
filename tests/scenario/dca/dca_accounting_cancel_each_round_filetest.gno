// PKGPATH: gno.land/r/demo/main

// DCA order - one order is cancelled every round. Each cancel refunds
// exactly the input of the order's unexecuted rounds, pays its accrued
// output, lowers the group orderAmount by its amount, deletes its execution
// logs, and leaves the other orders' claimable output unchanged. With no
// creation fee, a cancel before any round returns the whole deposit.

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
	// The owner gets back the whole deposit.
	h.Eq(orders[0].Ape*6, h.BalanceOf(h.FooPath, orders[0].Owner))
	_, err := dca.GetExecutionLogs(orders[0].ID, 10)
	h.Ok(err != nil, "a cancelled order's logs are gone with it")
	println("[INFO] order", orders[0].ID, "refund", refund)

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

	println("[SCENARIO] 4. Escrow: no FOO left, only rounding dust in BAR")
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	h.Ok(dust <= int64(len(orders)), "dust bounded")

	h.Eq(int64(0), h.Escrow(h.FooPath))
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust)

	println("[SCENARIO] done")
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=10
// [INFO] config protocolFeeRate=150
// [SCENARIO] 1. Seven 6-round orders; one is cancelled before any round
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=1200 rounds=1-6 deposit=7200 next=1234567920
// [INFO] log order=1 logs=[1-3 4-6]
// [INFO] escrow FOO=7200 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=1511 rounds=1-6 deposit=9066 next=1234567920
// [INFO] log order=2 logs=[1-3 4-6]
// [INFO] escrow FOO=16266 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=1822 rounds=1-6 deposit=10932 next=1234567920
// [INFO] log order=3 logs=[1-3 4-6]
// [INFO] escrow FOO=27198 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=2133 rounds=1-6 deposit=12798 next=1234567920
// [INFO] log order=4 logs=[1-3 4-6]
// [INFO] escrow FOO=39996 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=5 owner=user4 group=FOO>BAR:60:0 amountPerExecution=2444 rounds=1-6 deposit=14664 next=1234567920
// [INFO] log order=5 logs=[1-3 4-6]
// [INFO] escrow FOO=54660 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=6 owner=user5 group=FOO>BAR:60:0 amountPerExecution=2755 rounds=1-6 deposit=16530 next=1234567920
// [INFO] log order=6 logs=[1-3 4-6]
// [INFO] escrow FOO=71190 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=7 owner=user6 group=FOO>BAR:60:0 amountPerExecution=3066 rounds=1-6 deposit=18396 next=1234567920
// [INFO] log order=7 logs=[1-3 4-6]
// [INFO] escrow FOO=89586 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=1 owner=user0 refund=7200 paid=0 claimedAmount=0
// [INFO] escrow FOO=82386 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 refund 7200
// [SCENARIO] 2. Each round executes, then the next order is cancelled
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=13731 swapOut=13696 routerFee=20 executionFee=13 protocolFee=205 orderOut=13478 next=1234567980
// [INFO] escrow FOO=68655 BAR=13478 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=2 owner=user1 refund=7555 paid=1483 claimedAmount=1483
// [INFO] escrow FOO=61100 BAR=11995 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 1 order 2 refund 7555 claimed 1483 group orderAmount 12220
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=12220 swapOut=12175 routerFee=18 executionFee=12 protocolFee=182 orderOut=11981 next=1234568040
// [INFO] escrow FOO=48880 BAR=23976 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=3 owner=user2 refund=7288 paid=3574 claimedAmount=3574
// [INFO] escrow FOO=41592 BAR=20402 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 2 order 3 refund 7288 claimed 3574 group orderAmount 10398
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=10398 swapOut=10351 routerFee=15 executionFee=10 protocolFee=155 orderOut=10186 next=1234568100
// [INFO] escrow FOO=31194 BAR=30588 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=4 owner=user3 refund=6399 paid=6274 claimedAmount=6274
// [INFO] escrow FOO=24795 BAR=24314 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 3 order 4 refund 6399 claimed 6274 group orderAmount 8265
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=8265 swapOut=8221 routerFee=12 executionFee=8 protocolFee=123 orderOut=8090 next=1234568160
// [INFO] escrow FOO=16530 BAR=32404 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=5 owner=user4 refund=4888 paid=9581 claimedAmount=9581
// [INFO] escrow FOO=11642 BAR=22823 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 4 order 5 refund 4888 claimed 9581 group orderAmount 5821
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=5821 swapOut=5788 routerFee=8 executionFee=5 protocolFee=86 orderOut=5697 next=1234568220
// [INFO] escrow FOO=5821 BAR=28520 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=6 owner=user5 refund=2755 paid=13497 claimedAmount=13497
// [INFO] escrow FOO=3066 BAR=15023 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 5 order 6 refund 2755 claimed 13497 group orderAmount 3066
// [SCENARIO] 3. The last order runs to the end; cancelling it completes it with no refund
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=3066 swapOut=3047 routerFee=4 executionFee=3 protocolFee=45 orderOut=2999 next=1234568280
// [INFO] escrow FOO=0 BAR=18022 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=7 owner=user6 refund=0 paid=18019 claimedAmount=18019
// [INFO] escrow FOO=0 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-006]"
// [INFO] order 7 refund 0 claimed 18019 pro-rata floor 18018
// [SCENARIO] 4. Escrow: no FOO left, only rounding dust in BAR
// [INFO] total out 52431 paid 52428 dust 3
// [SCENARIO] done
