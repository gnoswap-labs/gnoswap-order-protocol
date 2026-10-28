// PKGPATH: gno.land/r/demo/main

// DCA order - orders of one group end at different rounds. At each end the
// order stops selling (group orderAmount drops by exactly its amount), its
// claimable output freezes at the end-round snapshot, and it is paid
// exactly; the final escrow holds only rounding dust.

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
	h.SetExecutionFeeRate(0, cur, 25)
	h.SetProtocolFeeRate(0, cur, 200)

	println("[SCENARIO] 1. Six orders with 1..6 rounds; a late 2-round order joins before round 3")

	orders := []*h.Order{}
	for i := 0; i < 6; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(1000+i*517), int64(i+1)))
	}

	g := h.ModelGroup(groupID)

	println("[SCENARIO] 2. Each round: ended orders stop selling and their claim freezes")

	frozen := map[uint64]int64{}
	for round := uint64(1); g.OrderAmount() > 0; round++ {
		if round == 3 {
			testing.SetRealm(h.User("late"))
			orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3333, 2)) // rounds 3-4
		}

		before := g.OrderAmount()

		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		in, _ := h.Execute(0, cur, groupID)
		h.Eq(before, in)

		ended := int64(0)

		for _, o := range orders {
			if o.End == round {
				ended += o.Ape
			}
		}

		h.Eq(before-ended, h.MustGroup(dca.GetGroup(groupID)).OrderAmount())

		for id, amount := range frozen {
			if h.OrderExists(id) {
				h.Eq(amount, dca.GetClaimableAmount(id))
			}
		}

		for _, o := range orders {
			if o.End == round {
				frozen[o.ID] = dca.GetClaimableAmount(o.ID)
				println("[INFO] round", round, "order", o.ID, "ended; claimable", frozen[o.ID])
			}
		}

		// Odd orders are claimed right at their end, the rest after all rounds.
		for _, o := range orders {
			if o.End == round && o.ID%2 == 1 {
				h.Eq(frozen[o.ID], h.Claim(0, cur, o))
				h.Ok(!h.OrderExists(o.ID), "claimed at its end: completed and deleted")
			}
		}
	}

	h.Eq(uint64(6), g.Round)

	println("[SCENARIO] 3. Remaining orders claim their frozen amounts")

	for _, o := range orders {
		if o.Active {
			h.Eq(frozen[o.ID], h.Claim(0, cur, o))
		}

		println("[INFO] order", o.ID, "ape", o.Ape, "rounds", o.Rounds, "paid", o.Paid, "pro-rata floor", o.FloorSum)
	}

	println("[SCENARIO] 4. Final escrow: no input left, BAR dust only")
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	h.Ok(dust <= int64(len(orders)), "dust at most one unit per order")
	h.Eq(int64(0), h.MustGroup(dca.GetGroup(groupID)).ActiveOrderCount())
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust)

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Six orders with 1..6 rounds; a late 2-round order joins before round 3
// [SCENARIO] 2. Each round: ended orders stop selling and their claim freezes
// [INFO] round 1 order 1 ended; claimable 975
// [INFO] round 2 order 2 ended; claimable 2956
// [INFO] round 3 order 3 ended; claimable 5943
// [INFO] round 4 order 4 ended; claimable 9933
// [INFO] round 4 order 7 ended; claimable 6482
// [INFO] round 5 order 5 ended; claimable 14926
// [INFO] round 6 order 6 ended; claimable 20922
// [SCENARIO] 3. Remaining orders claim their frozen amounts
// [INFO] order 1 ape 1000 rounds 1 paid 975 pro-rata floor 975
// [INFO] order 2 ape 1517 rounds 2 paid 2956 pro-rata floor 2956
// [INFO] order 3 ape 2034 rounds 3 paid 5943 pro-rata floor 5943
// [INFO] order 4 ape 2551 rounds 4 paid 9933 pro-rata floor 9932
// [INFO] order 5 ape 3068 rounds 5 paid 14926 pro-rata floor 14924
// [INFO] order 6 ape 3585 rounds 6 paid 20922 pro-rata floor 20921
// [INFO] order 7 ape 3333 rounds 2 paid 6482 pro-rata floor 6481
// [SCENARIO] 4. Final escrow: no input left, BAR dust only
// [INFO] total out 62140 paid 62137 dust 3
// [SCENARIO] done
