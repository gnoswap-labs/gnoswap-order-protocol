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
	h.SetExecutionFeeRate(0, cur, 200)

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
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=200
// [SCENARIO] 1. Six orders with 1..6 rounds; a late 2-round order joins before round 3
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-1 deposit=1000 next=1234567920
// [INFO] log order=1 logs=[1]
// [INFO] escrow FOO=1000 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=1517 rounds=1-2 deposit=3034 next=1234567920
// [INFO] log order=2 logs=[1-2]
// [INFO] escrow FOO=4034 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=2034 rounds=1-3 deposit=6102 next=1234567920
// [INFO] log order=3 logs=[1-3]
// [INFO] escrow FOO=10136 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=2551 rounds=1-4 deposit=10204 next=1234567920
// [INFO] log order=4 logs=[1-3 4]
// [INFO] escrow FOO=20340 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=5 owner=user4 group=FOO>BAR:60:0 amountPerExecution=3068 rounds=1-5 deposit=15340 next=1234567920
// [INFO] log order=5 logs=[1-3 4-5]
// [INFO] escrow FOO=35680 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] create order=6 owner=user5 group=FOO>BAR:60:0 amountPerExecution=3585 rounds=1-6 deposit=21510 next=1234567920
// [INFO] log order=6 logs=[1-3 4-6]
// [INFO] escrow FOO=57190 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [SCENARIO] 2. Each round: ended orders stop selling and their claim freezes
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=13755 swapOut=13720 routerFee=20 executionFee=274 orderOut=13446 next=1234567980
// [INFO] escrow FOO=43435 BAR=13446 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 1 order 1 ended; claimable 977
// [INFO] claim order=1 owner=user0 paid=977 claimedAmount=977 debtX128=332638073836345952724720826719560550435 status=completed
// [INFO] escrow FOO=43435 BAR=12469 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=12755 swapOut=12708 routerFee=19 executionFee=254 orderOut=12454 next=1234568040
// [INFO] escrow FOO=30680 BAR=24923 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 2 order 2 ended; claimable 2964
// [INFO] create order=7 owner=late group=FOO>BAR:60:0 amountPerExecution=3333 rounds=3-4 deposit=6666 next=1234568040
// [INFO] log order=7 logs=[3-4]
// [INFO] escrow FOO=37346 BAR=24923 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=14571 swapOut=14503 routerFee=21 executionFee=290 orderOut=14213 next=1234568100
// [INFO] escrow FOO=22775 BAR=39136 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 3 order 3 ended; claimable 5958
// [INFO] claim order=3 owner=user2 paid=5958 claimedAmount=5958 debtX128=996812107430641245779833906749401375182 status=completed
// [INFO] escrow FOO=22775 BAR=33178 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=12537 swapOut=12465 routerFee=18 executionFee=249 orderOut=12216 next=1234568160
// [INFO] escrow FOO=10238 BAR=45394 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 4 order 4 ended; claimable 9958
// [INFO] round 4 order 7 ended; claimable 6498
// [INFO] claim order=7 owner=late paid=6498 claimedAmount=6498 debtX128=1328381812647693512643404474220605049996 status=completed
// [INFO] escrow FOO=10238 BAR=38896 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=6653 swapOut=6610 routerFee=9 executionFee=132 orderOut=6478 next=1234568220
// [INFO] escrow FOO=3585 BAR=45374 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 5 order 5 ended; claimable 14964
// [INFO] claim order=5 owner=user4 paid=14964 claimedAmount=14964 debtX128=1659713418376513498561898493000553114600 status=completed
// [INFO] escrow FOO=3585 BAR=30410 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=3585 swapOut=3560 routerFee=5 executionFee=71 orderOut=3489 next=1234568280
// [INFO] escrow FOO=0 BAR=33899 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round 6 order 6 ended; claimable 20974
// [SCENARIO] 3. Remaining orders claim their frozen amounts
// [INFO] order 1 ape 1000 rounds 1 paid 977 pro-rata floor 977
// [INFO] claim order=2 owner=user1 paid=2964 claimedAmount=2964 debtX128=664890257108268149821770404215071432871 status=completed
// [INFO] escrow FOO=0 BAR=30935 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 2 ape 1517 rounds 2 paid 2964 pro-rata floor 2963
// [INFO] order 3 ape 2034 rounds 3 paid 5958 pro-rata floor 5958
// [INFO] claim order=4 owner=user3 paid=9958 claimedAmount=9958 debtX128=1328381812647693512643404474220605049996 status=completed
// [INFO] escrow FOO=0 BAR=20977 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 4 ape 2551 rounds 4 paid 9958 pro-rata floor 9956
// [INFO] order 5 ape 3068 rounds 5 paid 14964 pro-rata floor 14962
// [INFO] claim order=6 owner=user5 paid=20974 claimedAmount=20974 debtX128=1990883621497058630786086500065947616627 status=completed
// [INFO] escrow FOO=0 BAR=3 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 6 ape 3585 rounds 6 paid 20974 pro-rata floor 20972
// [INFO] order 7 ape 3333 rounds 2 paid 6498 pro-rata floor 6498
// [SCENARIO] 4. Final escrow: no input left, BAR dust only
// [INFO] total out 62296 paid 62293 dust 3
// [SCENARIO] done
