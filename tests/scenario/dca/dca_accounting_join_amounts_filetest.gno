// PKGPATH: gno.land/r/demo/main

// DCA order - amounts at the moment an order joins a running group: the
// deposit (exactly the input, no creation fee), escrow, group orderAmount,
// the order's three-round execution logs, and that a joiner never shares
// the output of rounds executed before it joined.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	u256 "gno.land/p/gnoswap/uint256/v1"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 50) // 0.5% of the swap output

	apes := []int64{333, 1000, 4999, 77, 2500}
	counts := []int64{4, 2, 3, 5, 1}
	orders := []*h.Order{}
	q128 := u256.Zero().Lsh(u256.One(), 128)

	println("[SCENARIO] 1. Each round a new order joins, then the round runs")

	for i := range apes {
		user := h.User(ufmt.Sprintf("user%d", i))
		before := int64(0)

		if i > 0 {
			before = h.ModelGroup(groupID).OrderAmount()
		}

		escrowBefore := h.Escrow(h.FooPath)

		testing.SetRealm(user)

		o := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i])
		orders = append(orders, o)
		g := h.ModelGroup(groupID)

		// The deposit is exactly the input, all held in escrow.
		input := apes[i] * counts[i]
		h.Eq(escrowBefore+input, h.Escrow(h.FooPath))
		h.Eq(int64(0), h.BalanceOf(h.FooPath, user.Address()))
		println("[INFO] order", o.ID, "input", input, "start", o.Start, "end", o.End)

		// The group sells the new order from the next round on.
		h.Eq(before+apes[i], h.MustGroup(dca.GetGroup(groupID)).OrderAmount())

		// The order stores one log per three of its rounds: start+1 .. end.
		logs := h.ExecutionLogs(o.ID)
		h.Eq(int((counts[i]+2)/3), len(logs))
		h.Eq(g.Round+1, logs[0].FirstRound())
		h.Eq(o.End, logs[len(logs)-1].LastRound())

		// The joiner's debt is the current accumulator: nothing to claim.
		h.Eq(int64(0), dca.GetClaimableAmount(o.ID))

		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		_, out := h.Execute(0, cur, groupID)

		// After its first round the joiner owns exactly ape/in of that round.
		delta := u256.MulDiv(u256.NewUint(uint64(out)), q128, u256.NewUint(uint64(g.LastIn)))
		want := int64(u256.MulDiv(delta, u256.NewUint(uint64(o.Ape)), q128).Uint64())
		h.Eq(want, dca.GetClaimableAmount(o.ID))
		h.Ok(want <= out*o.Ape/g.LastIn, "a joiner never gets more than its share of its first round")

		// A claim one round into a three-round log releases no log.
		testing.SetRealm(user)
		h.Claim(0, cur, o)

		if o.Active {
			h.Eq((counts[i]+2)/3, h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount())
		}
	}

	println("[SCENARIO] 2. Finish all rounds and settle every order")

	g := h.ModelGroup(groupID)
	testing.SetRealm(h.KeeperRealm)

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		h.Execute(0, cur, groupID)
	}

	for _, o := range orders {
		if o.Active {
			h.Claim(0, cur, o)
		}

		println("[INFO] order", o.ID, "rounds", o.Rounds, "paid", o.Paid, "pro-rata floor", o.FloorSum)
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Ok(h.Escrow(h.BarPath) <= int64(2*len(orders)), "dust bounded")

	println("[INFO] dust", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=50
// [SCENARIO] 1. Each round a new order joins, then the round runs
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=333 rounds=1-4 deposit=1332 next=1234567920
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=1332 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 input 1332 start 0 end 4
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=333 swapOut=331 routerFee=0 executionFee=1 protocolFee=0 orderOut=330 next=1234567980
// [INFO] escrow FOO=999 BAR=330 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=329 claimedAmount=329 debtX128=337216760011740819648389250608058587929 status=active
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=999 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=1000 rounds=2-3 deposit=2000 next=1234567980
// [INFO] log order=2 logs=[2-3]
// [INFO] escrow FOO=2999 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 2 input 2000 start 1 end 3
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=1333 swapOut=1330 routerFee=1 executionFee=6 protocolFee=1 orderOut=1323 next=1234568040
// [INFO] escrow FOO=1666 BAR=1324 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=user1 paid=992 claimedAmount=992 debtX128=674946370991787021570403208321658995848 status=active
// [INFO] log order=2 logs=[2-3]
// [INFO] escrow FOO=1666 BAR=332 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=4999 rounds=3-5 deposit=14997 next=1234568040
// [INFO] log order=3 logs=[3-5]
// [INFO] escrow FOO=16663 BAR=332 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 3 input 14997 start 2 end 5
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=6332 swapOut=6316 routerFee=9 executionFee=31 protocolFee=9 orderOut=6276 next=1234568100
// [INFO] escrow FOO=10331 BAR=6608 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=4954 claimedAmount=4954 debtX128=1012219291837619269943135210254978214909 status=active
// [INFO] log order=3 logs=[3-5]
// [INFO] escrow FOO=10331 BAR=1654 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=77 rounds=4-8 deposit=385 next=1234568100
// [INFO] log order=4 logs=[4-6 7-8]
// [INFO] escrow FOO=10716 BAR=1654 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 4 input 385 start 3 end 8
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=5409 swapOut=5393 routerFee=8 executionFee=26 protocolFee=8 orderOut=5359 next=1234568160
// [INFO] escrow FOO=5307 BAR=7013 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=4 owner=user3 paid=76 claimedAmount=76 debtX128=1349356138635420938588027893047887411653 status=active
// [INFO] log order=4 logs=[4-6 7-8]
// [INFO] escrow FOO=5307 BAR=6937 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=5 owner=user4 group=FOO>BAR:60:0 amountPerExecution=2500 rounds=5-5 deposit=2500 next=1234568160
// [INFO] log order=5 logs=[5]
// [INFO] escrow FOO=7807 BAR=6937 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 5 input 2500 start 4 end 5
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=7576 swapOut=7550 routerFee=11 executionFee=37 protocolFee=11 orderOut=7502 next=1234568220
// [INFO] escrow FOO=231 BAR=14439 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=5 owner=user4 paid=2475 claimedAmount=2475 debtX128=1686314733756973255496981998770316810061 status=completed
// [INFO] escrow FOO=231 BAR=11964 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. Finish all rounds and settle every order
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=77 swapOut=75 routerFee=0 executionFee=0 protocolFee=0 orderOut=75 next=1234568280
// [INFO] escrow FOO=154 BAR=12039 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=7 executor=keeper amountIn=77 swapOut=75 routerFee=0 executionFee=0 protocolFee=0 orderOut=75 next=1234568340
// [INFO] escrow FOO=77 BAR=12114 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=8 executor=keeper amountIn=77 swapOut=75 routerFee=0 executionFee=0 protocolFee=0 orderOut=75 next=1234568400
// [INFO] escrow FOO=0 BAR=12189 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=990 claimedAmount=1319 debtX128=1349356138635420938588027893047887411653 status=completed
// [INFO] escrow FOO=0 BAR=11199 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 rounds 4 paid 1319 pro-rata floor 1319
// [INFO] claim order=2 owner=user1 paid=991 claimedAmount=1983 debtX128=1012219291837619269943135210254978214909 status=completed
// [INFO] escrow FOO=0 BAR=10208 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 2 rounds 2 paid 1983 pro-rata floor 1983
// [INFO] claim order=3 owner=user2 paid=9902 claimedAmount=14856 debtX128=1686314733756973255496981998770316810061 status=completed
// [INFO] escrow FOO=0 BAR=306 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 3 rounds 3 paid 14856 pro-rata floor 14856
// [INFO] claim order=4 owner=user3 paid=301 claimedAmount=377 debtX128=2680646325409066168214635072434574570808 status=completed
// [INFO] escrow FOO=0 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 4 rounds 5 paid 377 pro-rata floor 377
// [INFO] order 5 rounds 1 paid 2475 pro-rata floor 2475
// [INFO] dust 5
// [SCENARIO] done
