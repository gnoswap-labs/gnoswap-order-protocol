// PKGPATH: gno.land/r/demo/main

// DCA order - every owner claims after every round. Each claim pays exactly
// the output accrued since the previous claim and releases each execution
// log once its three rounds executed, a second claim in the same round pays
// and releases nothing, and a third party may trigger a claim (the output
// still goes to the owner).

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
	h.SetExecutionFeeRate(0, cur, 50)
	h.SetProtocolFeeRate(0, cur, 300)

	println("[SCENARIO] 1. Four orders, different sizes and lengths")

	apes := []int64{1000, 3333, 7, 25_000}
	counts := []int64{5, 3, 4, 2}
	orders := []*h.Order{}
	users := []runtime.Realm{}

	for i := range apes {
		users = append(users, h.User(ufmt.Sprintf("user%d", i)))
		testing.SetRealm(users[i])
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i]))
	}

	g := h.ModelGroup(groupID)
	stranger := h.User("stranger")

	println("[SCENARIO] 2. After every round each owner claims exactly the new output")

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		_, out := h.Execute(0, cur, groupID)
		paidRound := int64(0)

		for i, o := range orders {
			if !o.Active {
				continue
			}

			ownerBefore := h.BalanceOf(h.BarPath, o.Owner)

			if i == 1 {
				testing.SetRealm(stranger) // a third party triggers the claim
			} else {
				testing.SetRealm(users[i])
			}

			got := h.Claim(0, cur, o)
			h.Eq(ownerBefore+got, h.BalanceOf(h.BarPath, o.Owner))
			h.Eq(int64(0), h.BalanceOf(h.BarPath, stranger.Address()))

			paidRound += got

			// A second claim in the same round pays and releases nothing.
			if o.Active {
				h.Eq(o.LogCount(), h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount())
				debt := h.MustOrder(dca.GetOrder(o.ID)).DebtX128().ToString()
				h.Eq(int64(0), h.Claim(0, cur, o))
				h.Eq(debt, h.MustOrder(dca.GetOrder(o.ID)).DebtX128().ToString())
			}
		}

		h.Ok(paidRound <= out && out-paidRound <= int64(len(orders)), "a round's claims pay its output minus dust")
		println("[INFO] round", g.Round, "out", out, "claimed", paidRound)
	}

	println("[SCENARIO] 3. Every order completed; per-order totals match the pro-rata split")

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		println("[INFO] order", o.ID, "paid", o.Paid, "pro-rata floor", o.FloorSum, "claims", o.Settled)
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust)

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Four orders, different sizes and lengths
// [SCENARIO] 2. After every round each owner claims exactly the new output
// [INFO] round 1 out 28225 claimed 28222
// [INFO] round 2 out 28160 claimed 28157
// [INFO] round 3 out 4160 claimed 4158
// [INFO] round 4 out 966 claimed 965
// [INFO] round 5 out 959 claimed 958
// [SCENARIO] 3. Every order completed; per-order totals match the pro-rata split
// [INFO] order 1 paid 4795 pro-rata floor 4796 claims 5
// [INFO] order 2 paid 9598 pro-rata floor 9598 claims 3
// [INFO] order 3 paid 24 pro-rata floor 24 claims 4
// [INFO] order 4 paid 48043 pro-rata floor 48043 claims 2
// [INFO] total out 62470 paid 62460 dust 10
// [SCENARIO] done
