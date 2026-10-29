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
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 50 bps
// [SCENARIO] 1. Each round a new order joins, then the round runs
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 333 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 1332 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 1332 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 1 input 1332 start 0 end 4
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 333, amountOutMin 331
//     round   : 1, sold 333 FOO, swap out 331 BAR, router fee 0 BAR, execution fee 1 BAR
//     orders  : receive 330 BAR, next round at 1234567980
//     escrow  : 999 FOO, 330 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 329 BAR to user0, 329 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 999 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 2-3, deposit 2000 FOO, next round at 1234567980
//     logs    : rounds 2-3
//     escrow  : 2999 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 2 input 2000 start 1 end 3
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1333, amountOutMin 1330
//     round   : 2, sold 1333 FOO, swap out 1330 BAR, router fee 1 BAR, execution fee 6 BAR
//     orders  : receive 1324 BAR, next round at 1234568040
//     escrow  : 1666 FOO, 1325 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by user1
//     paid    : 993 BAR to user1, 993 BAR claimed in total, active
//     logs    : rounds 2-3
//     escrow  : 1666 FOO, 332 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 4999 FOO per round, 3 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 3-5, deposit 14997 FOO, next round at 1234568040
//     logs    : rounds 3-5
//     escrow  : 16663 FOO, 332 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 3 input 14997 start 2 end 5
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 6332, amountOutMin 6316
//     round   : 3, sold 6332 FOO, swap out 6316 BAR, router fee 9 BAR, execution fee 31 BAR
//     orders  : receive 6285 BAR, next round at 1234568100
//     escrow  : 10331 FOO, 6617 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 4961 BAR to user2, 4961 BAR claimed in total, active
//     logs    : rounds 3-5
//     escrow  : 10331 FOO, 1656 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 77 FOO per round, 5 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 4-8, deposit 385 FOO, next round at 1234568100
//     logs    : rounds 4-6, 7-8
//     escrow  : 10716 FOO, 1656 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 4 input 385 start 3 end 8
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 5409, amountOutMin 5393
//     round   : 4, sold 5409 FOO, swap out 5393 BAR, router fee 8 BAR, execution fee 26 BAR
//     orders  : receive 5367 BAR, next round at 1234568160
//     escrow  : 5307 FOO, 7023 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #4 by user3
//     paid    : 76 BAR to user3, 76 BAR claimed in total, active
//     logs    : rounds 4-6, 7-8
//     escrow  : 5307 FOO, 6947 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2500 FOO per round, 1 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 5, deposit 2500 FOO, next round at 1234568160
//     logs    : rounds 5
//     escrow  : 7807 FOO, 6947 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 5 input 2500 start 4 end 5
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 7576, amountOutMin 7550
//     round   : 5, sold 7576 FOO, swap out 7550 BAR, router fee 11 BAR, execution fee 37 BAR
//     orders  : receive 7513 BAR, next round at 1234568220
//     escrow  : 231 FOO, 14460 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #5 by user4
//     paid    : 2479 BAR to user4, 2479 BAR claimed in total, completed
//     escrow  : 231 FOO, 11981 BAR, pending execution fee 0 FOO / 0 BAR
// [SCENARIO] 2. Finish all rounds and settle every order
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 77, amountOutMin 75
//     round   : 6, sold 77 FOO, swap out 75 BAR, router fee 0 BAR, execution fee 0 BAR
//     orders  : receive 75 BAR, next round at 1234568280
//     escrow  : 154 FOO, 12056 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 77, amountOutMin 75
//     round   : 7, sold 77 FOO, swap out 75 BAR, router fee 0 BAR, execution fee 0 BAR
//     orders  : receive 75 BAR, next round at 1234568340
//     escrow  : 77 FOO, 12131 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 77, amountOutMin 75
//     round   : 8, sold 77 FOO, swap out 75 BAR, router fee 0 BAR, execution fee 0 BAR
//     orders  : receive 75 BAR, next round at 1234568400
//     escrow  : 0 FOO, 12206 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by keeper
//     paid    : 991 BAR to user0, 1320 BAR claimed in total, completed
//     escrow  : 0 FOO, 11215 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 1 rounds 4 paid 1320 pro-rata floor 1320
// [INFO] Claim order #2 by keeper
//     paid    : 992 BAR to user1, 1985 BAR claimed in total, completed
//     escrow  : 0 FOO, 10223 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 2 rounds 2 paid 1985 pro-rata floor 1985
// [INFO] Claim order #3 by keeper
//     paid    : 9917 BAR to user2, 14878 BAR claimed in total, completed
//     escrow  : 0 FOO, 306 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 3 rounds 3 paid 14878 pro-rata floor 14878
// [INFO] Claim order #4 by keeper
//     paid    : 301 BAR to user3, 377 BAR claimed in total, completed
//     escrow  : 0 FOO, 5 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] order 4 rounds 5 paid 377 pro-rata floor 377
// [INFO] order 5 rounds 1 paid 2479 pro-rata floor 2479
// [INFO] dust 5
// [SCENARIO] done
