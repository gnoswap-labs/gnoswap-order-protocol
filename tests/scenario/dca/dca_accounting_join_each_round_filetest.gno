// PKGPATH: gno.land/r/demo/main

// DCA order - accounting when a new order joins one group every round until
// every order ends: deposits, escrow, keeper execution fee, protocol fee
// (router fee included at protocol_fee), per-order claims (Q128
// accumulator), and final dust, all checked exactly by the harness model.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetCreationFeeRate(0, cur, 50)  // 0.5%
	h.SetExecutionFeeRate(0, cur, 30) // 0.3%
	h.SetProtocolFeeRate(0, cur, 100) // 1%

	apes := []int64{1000, 2500, 700, 3000, 1234}
	counts := []int64{3, 2, 4, 3, 1}
	orders := []*h.Order{}

	println("[SCENARIO] 1. One order joins per round, each round executes")

	for i := range apes {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i]))

		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		in, out := h.Execute(0, cur, groupID)
		println("[INFO] round", h.ModelGroup(groupID).Round, "in", in, "out", out)
	}

	println("[SCENARIO] 2. Rounds keep running until every order ended")

	g := h.ModelGroup(groupID)
	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		in, out := h.Execute(0, cur, groupID)
		println("[INFO] round", g.Round, "in", in, "out", out)
	}

	h.Eq(uint64(6), g.Round) // user2 (rounds 3-6) and user3 (rounds 4-6) end last
	h.Eq("", h.DueIDs(dca.GetExecutableGroups("", 10)))

	println("[SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted")

	for i, o := range orders {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		paid := h.Claim(0, cur, o)
		println("[INFO] order", o.ID, "ape", o.Ape, "rounds", o.Rounds, "paid", paid, "pro-rata floor", o.FloorSum)
	}

	println("[SCENARIO] 4. Escrow keeps only creation fees (FOO) and rounding dust (BAR)")
	h.Eq(h.CreationFees(h.FooPath), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Ok(dust <= int64(len(orders)), "dust at most one unit per order")

	testing.SetRealm(h.AdminRealm)
	h.WithdrawAllCreationFees(0, cur)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust,
		"creation fees", h.WithdrawnCreationFees(h.FooPath))

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. One order joins per round, each round executes
// [INFO] round 1 in 1000 out 985
// [INFO] round 2 in 3500 out 3448
// [INFO] round 3 in 4200 out 4135
// [INFO] round 4 in 3700 out 3642
// [INFO] round 5 in 4934 out 4855
// [SCENARIO] 2. Rounds keep running until every order ended
// [INFO] round 6 in 3700 out 3640
// [SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted
// [INFO] order 1 ape 1000 rounds 3 paid 2954 pro-rata floor 2954
// [INFO] order 2 ape 2500 rounds 2 paid 4924 pro-rata floor 4923
// [INFO] order 3 ape 700 rounds 4 paid 2755 pro-rata floor 2754
// [INFO] order 4 ape 3000 rounds 3 paid 8856 pro-rata floor 8854
// [INFO] order 5 ape 1234 rounds 1 paid 1214 pro-rata floor 1214
// [SCENARIO] 4. Escrow keeps only creation fees (FOO) and rounding dust (BAR)
// [INFO] total out 20705 paid 20703 dust 2 creation fees 106
// [SCENARIO] done
