// PKGPATH: gno.land/r/demo/main

// DCA order - accounting when a new order joins one group every round until
// every order ends: deposits (exactly the input), escrow, the keeper's
// execution fee and the protocol fee taken from the swap output (router fee
// included at protocol_fee), per-order claims (Q128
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
	h.SetExecutionFeeRate(0, cur, 30) // 0.3% of the swap output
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

	println("[SCENARIO] 4. Escrow keeps no FOO and only rounding dust in BAR")
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Ok(dust <= int64(len(orders)), "dust at most one unit per order")
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust,
		"keeper fees", h.BalanceOf(h.BarPath, h.KeeperAddr))

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. One order joins per round, each round executes
// [INFO] round 1 in 1000 out 986
// [INFO] round 2 in 3500 out 3448
// [INFO] round 3 in 4200 out 4135
// [INFO] round 4 in 3700 out 3642
// [INFO] round 5 in 4934 out 4855
// [SCENARIO] 2. Rounds keep running until every order ended
// [INFO] round 6 in 3700 out 3640
// [SCENARIO] 3. Every owner claims; each order is paid its exact share and deleted
// [INFO] order 1 ape 1000 rounds 3 paid 2955 pro-rata floor 2955
// [INFO] order 2 ape 2500 rounds 2 paid 4924 pro-rata floor 4923
// [INFO] order 3 ape 700 rounds 4 paid 2755 pro-rata floor 2754
// [INFO] order 4 ape 3000 rounds 3 paid 8856 pro-rata floor 8854
// [INFO] order 5 ape 1234 rounds 1 paid 1214 pro-rata floor 1214
// [SCENARIO] 4. Escrow keeps no FOO and only rounding dust in BAR
// [INFO] total out 20706 paid 20704 dust 2 keeper fees 60
// [SCENARIO] done
