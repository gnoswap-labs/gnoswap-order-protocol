// PKGPATH: gno.land/r/demo/main

// DCA order - amounts at the moment an order joins a running group: the
// deposit (input + creation fee rounded up), escrow, pending creation fee,
// group orderAmount, the order's execution logs, and that a joiner never
// shares the output of rounds executed before it joined.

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
	h.SetCreationFeeRate(0, cur, 100) // 1%
	h.SetExecutionFeeRate(0, cur, 50) // 0.5%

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
		feeBefore := dca.GetPendingCreationFeeAmount(h.FooPath)

		testing.SetRealm(user)

		o := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i])
		orders = append(orders, o)
		g := h.ModelGroup(groupID)

		// Deposit = input + creation fee rounded up, all held in escrow.
		input := apes[i] * counts[i]
		fee := (input*100 + h.BPS - 1) / h.BPS
		h.Eq(escrowBefore+input+fee, h.Escrow(h.FooPath))
		h.Eq(feeBefore+fee, dca.GetPendingCreationFeeAmount(h.FooPath))
		println("[INFO] order", o.ID, "input", input, "creation fee", fee, "start", o.Start, "end", o.End)

		// The group sells the new order from the next round on.
		h.Eq(before+apes[i], h.MustGroup(dca.GetGroup(groupID)).OrderAmount())

		// The order stores one log per round it joins: start+1 .. end.
		logs := h.ExecutionLogs(o.ID)
		h.Eq(int(counts[i]), len(logs))
		h.Eq(g.Round+1, logs[0].Round())
		h.Eq(o.End, logs[len(logs)-1].Round())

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

		// Its claim releases its first round's log only.
		testing.SetRealm(user)
		h.Claim(0, cur, o)

		if o.Active {
			h.Eq(counts[i]-1, h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount())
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

	h.Eq(h.CreationFees(h.FooPath), h.Escrow(h.FooPath))
	h.Ok(h.Escrow(h.BarPath) <= int64(2*len(orders)), "dust bounded")

	testing.SetRealm(h.AdminRealm)
	h.WithdrawAllCreationFees(0, cur)
	println("[INFO] creation fees withdrawn", h.WithdrawnCreationFees(h.FooPath), "dust", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Each round a new order joins, then the round runs
// [INFO] order 1 input 1332 creation fee 14 start 0 end 4
// [INFO] order 2 input 2000 creation fee 20 start 1 end 3
// [INFO] order 3 input 14997 creation fee 150 start 2 end 5
// [INFO] order 4 input 385 creation fee 4 start 3 end 8
// [INFO] order 5 input 2500 creation fee 25 start 4 end 5
// [SCENARIO] 2. Finish all rounds and settle every order
// [INFO] order 1 rounds 4 paid 1320 pro-rata floor 1320
// [INFO] order 2 rounds 2 paid 1985 pro-rata floor 1985
// [INFO] order 3 rounds 3 paid 14877 pro-rata floor 14877
// [INFO] order 4 rounds 5 paid 377 pro-rata floor 377
// [INFO] order 5 rounds 1 paid 2479 pro-rata floor 2479
// [INFO] creation fees withdrawn 213 dust 5
// [SCENARIO] done
