// PKGPATH: gno.land/r/demo/main

// DCA order - amounts at the moment an order joins a running group: the
// deposit (exactly the input, no creation fee), escrow, group orderAmount,
// the order's three-round execution logs, and that a joiner never shares
// the output of rounds executed before it joined. Its claims pay that output
// net of the execution fee snapshotted when it joined.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	u256 "gno.land/p/gnoswap/uint256/v1"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	orders []*h.Order
)

func main(cur realm) {
	setup(cur)
	joinEachRound(cur)
	settleAllOrders(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 50) // 0.5% of each order's output, charged at payout
	println()
}

func joinEachRound(cur realm) {
	println("[SCENARIO] 1. Each round a new order joins, then the round runs")

	apes := []int64{333, 1000, 4999, 77, 2500}
	counts := []int64{4, 2, 3, 5, 1}
	q128 := u256.Zero().Lsh(u256.One(), 128)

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
		h.Info(ufmt.Sprintf("Order #%d joined with %d FOO in escrow, after round %d, running rounds %d-%d", o.ID, input, o.Start, o.Start+1, o.End))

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

		// After its first round the joiner owns exactly ape/in of that round's
		// gross output; its claim pays that less floor(gross * 50 / 10000).
		h.Eq(int64(50), o.Rate)

		delta := u256.MulDiv(u256.NewUint(uint64(out)), q128, u256.NewUint(uint64(g.LastIn)))
		gross := int64(u256.MulDiv(delta, u256.NewUint(uint64(o.Ape)), q128).Uint64())
		fee := gross * 50 / h.BPS
		want := gross - fee
		h.Eq(want, dca.GetClaimableAmount(o.ID))
		h.Ok(gross <= out*o.Ape/g.LastIn, "a joiner never gets more than its share of its first round")
		h.Info(ufmt.Sprintf("Order #%d can claim %d BAR of the round's %d BAR (%d of %d FOO sold, %d BAR execution fee)",
			o.ID, want, out, o.Ape, g.LastIn, fee))

		// A claim one round into a three-round log releases no log.
		testing.SetRealm(user)
		h.Eq(want, h.Claim(0, cur, o))
		h.Eq(fee, o.Fee)

		if o.Active {
			h.Eq((counts[i]+2)/3, h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount())
		}
	}

	println()
}

func settleAllOrders(cur realm) {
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

		h.Eq((o.Paid+o.Fee)*50/h.BPS, o.Fee)
		h.Info(ufmt.Sprintf("Order #%d: %d rounds, paid %d BAR after a %d BAR execution fee (pro-rata floor %d BAR)",
			o.ID, o.Rounds, o.Paid, o.Fee, o.FloorSum))
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	// Besides the dust, the escrow holds the fees of the claims made after
	// the last round: no round has forwarded them yet.
	pending := h.PendingExecutionFee(h.BarPath)
	h.Eq(h.TotalCharged(h.BarPath)-h.TotalForwarded(h.BarPath), pending)

	dust := h.Escrow(h.BarPath) - pending
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath)-h.TotalCharged(h.BarPath), dust)
	h.Ok(dust <= int64(2*len(orders)), "dust bounded")

	h.Info(ufmt.Sprintf("Escrow: %d BAR execution fee pending, %d BAR dust", pending, dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 50 bps
//
// [SCENARIO] 1. Each round a new order joins, then the round runs
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 333 FOO per round, 4 rounds, execution fee 50 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 1332 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 1332 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #1 joined with 1332 FOO in escrow, after round 0, running rounds 1-4
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 333, amountOutMin 331
//     round   : 1, sold 333 FOO, swap out 331 BAR, max order fee rate 50 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 331 BAR before their execution fees, next round at 1234567980
//     escrow  : 999 FOO, 331 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #1 can claim 329 BAR of the round's 331 BAR (333 of 333 FOO sold, 1 BAR execution fee)
// [INFO] Claim order #1 by user0
//     paid    : 329 BAR to user0, 329 BAR claimed in total, execution fee 1 BAR at 50 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 999 FOO, 2 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds, execution fee 50 bps
//     order   : #2 in FOO>BAR:60:0, rounds 2-3, deposit 2000 FOO, next round at 1234567980
//     logs    : rounds 2-3
//     escrow  : 2999 FOO, 2 BAR, pending execution fee 0 FOO / 1 BAR
// [INFO] Order #2 joined with 2000 FOO in escrow, after round 1, running rounds 2-3
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1333, amountOutMin 1331
//     round   : 2, sold 1333 FOO, swap out 1331 BAR, max order fee rate 50 bps, pending execution fee forwarded 1 BAR
//     orders  : receive 1331 BAR before their execution fees, next round at 1234568040
//     escrow  : 1666 FOO, 1332 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #2 can claim 994 BAR of the round's 1331 BAR (1000 of 1333 FOO sold, 4 BAR execution fee)
// [INFO] Claim order #2 by user1
//     paid    : 994 BAR to user1, 994 BAR claimed in total, execution fee 4 BAR at 50 bps, active
//     logs    : rounds 2-3
//     escrow  : 1666 FOO, 338 BAR, pending execution fee 0 FOO / 4 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 4999 FOO per round, 3 rounds, execution fee 50 bps
//     order   : #3 in FOO>BAR:60:0, rounds 3-5, deposit 14997 FOO, next round at 1234568040
//     logs    : rounds 3-5
//     escrow  : 16663 FOO, 338 BAR, pending execution fee 0 FOO / 4 BAR
// [INFO] Order #3 joined with 14997 FOO in escrow, after round 2, running rounds 3-5
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 6332, amountOutMin 6325
//     round   : 3, sold 6332 FOO, swap out 6325 BAR, max order fee rate 50 bps, pending execution fee forwarded 4 BAR
//     orders  : receive 6325 BAR before their execution fees, next round at 1234568100
//     escrow  : 10331 FOO, 6659 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #3 can claim 4969 BAR of the round's 6325 BAR (4999 of 6332 FOO sold, 24 BAR execution fee)
// [INFO] Claim order #3 by user2
//     paid    : 4969 BAR to user2, 4969 BAR claimed in total, execution fee 24 BAR at 50 bps, active
//     logs    : rounds 3-5
//     escrow  : 10331 FOO, 1690 BAR, pending execution fee 0 FOO / 24 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 77 FOO per round, 5 rounds, execution fee 50 bps
//     order   : #4 in FOO>BAR:60:0, rounds 4-8, deposit 385 FOO, next round at 1234568100
//     logs    : rounds 4-6, 7-8
//     escrow  : 10716 FOO, 1690 BAR, pending execution fee 0 FOO / 24 BAR
// [INFO] Order #4 joined with 385 FOO in escrow, after round 3, running rounds 4-8
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 5409, amountOutMin 5401
//     round   : 4, sold 5409 FOO, swap out 5401 BAR, max order fee rate 50 bps, pending execution fee forwarded 24 BAR
//     orders  : receive 5401 BAR before their execution fees, next round at 1234568160
//     escrow  : 5307 FOO, 7067 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #4 can claim 76 BAR of the round's 5401 BAR (77 of 5409 FOO sold, 0 BAR execution fee)
// [INFO] Claim order #4 by user3
//     paid    : 76 BAR to user3, 76 BAR claimed in total, execution fee 0 BAR at 50 bps, active
//     logs    : rounds 4-6, 7-8
//     escrow  : 5307 FOO, 6991 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 1 rounds, execution fee 50 bps
//     order   : #5 in FOO>BAR:60:0, rounds 5, deposit 2500 FOO, next round at 1234568160
//     logs    : rounds 5
//     escrow  : 7807 FOO, 6991 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #5 joined with 2500 FOO in escrow, after round 4, running rounds 5-5
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 7576, amountOutMin 7561
//     round   : 5, sold 7576 FOO, swap out 7561 BAR, max order fee rate 50 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 7561 BAR before their execution fees, next round at 1234568220
//     escrow  : 231 FOO, 14552 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #5 can claim 2483 BAR of the round's 7561 BAR (2500 of 7576 FOO sold, 12 BAR execution fee)
// [INFO] Claim order #5 by user4
//     paid    : 2483 BAR to user4, 2483 BAR claimed in total, execution fee 12 BAR at 50 bps, completed
//     escrow  : 231 FOO, 12069 BAR, pending execution fee 0 FOO / 12 BAR
//
// [SCENARIO] 2. Finish all rounds and settle every order
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 77, amountOutMin 75
//     round   : 6, sold 77 FOO, swap out 75 BAR, max order fee rate 50 bps, pending execution fee forwarded 12 BAR
//     orders  : receive 75 BAR before their execution fees, next round at 1234568280
//     escrow  : 154 FOO, 12132 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 77, amountOutMin 75
//     round   : 7, sold 77 FOO, swap out 75 BAR, max order fee rate 50 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 75 BAR before their execution fees, next round at 1234568340
//     escrow  : 77 FOO, 12207 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 77, amountOutMin 75
//     round   : 8, sold 77 FOO, swap out 75 BAR, max order fee rate 50 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 75 BAR before their execution fees, next round at 1234568400
//     escrow  : 0 FOO, 12282 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by keeper
//     paid    : 992 BAR to user0, 1321 BAR claimed in total, execution fee 6 BAR at 50 bps, completed
//     escrow  : 0 FOO, 11290 BAR, pending execution fee 0 FOO / 5 BAR
// [INFO] Order #1: 4 rounds, paid 1321 BAR after a 6 BAR execution fee (pro-rata floor 1327 BAR)
// [INFO] Claim order #2 by keeper
//     paid    : 993 BAR to user1, 1987 BAR claimed in total, execution fee 9 BAR at 50 bps, completed
//     escrow  : 0 FOO, 10297 BAR, pending execution fee 0 FOO / 10 BAR
// [INFO] Order #2: 2 rounds, paid 1987 BAR after a 9 BAR execution fee (pro-rata floor 1996 BAR)
// [INFO] Claim order #3 by keeper
//     paid    : 9930 BAR to user2, 14899 BAR claimed in total, execution fee 74 BAR at 50 bps, completed
//     escrow  : 0 FOO, 367 BAR, pending execution fee 0 FOO / 60 BAR
// [INFO] Order #3: 3 rounds, paid 14899 BAR after a 74 BAR execution fee (pro-rata floor 14973 BAR)
// [INFO] Claim order #4 by keeper
//     paid    : 300 BAR to user3, 376 BAR claimed in total, execution fee 1 BAR at 50 bps, completed
//     escrow  : 0 FOO, 67 BAR, pending execution fee 0 FOO / 61 BAR
// [INFO] Order #4: 5 rounds, paid 376 BAR after a 1 BAR execution fee (pro-rata floor 377 BAR)
// [INFO] Order #5: 1 rounds, paid 2483 BAR after a 12 BAR execution fee (pro-rata floor 2495 BAR)
// [INFO] Escrow: 61 BAR execution fee pending, 6 BAR dust
//
// [SCENARIO] done
