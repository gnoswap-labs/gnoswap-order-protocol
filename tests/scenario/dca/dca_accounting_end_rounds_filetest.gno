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

var (
	groupID = h.FooBar(h.Minute)

	orders []*h.Order
	frozen = map[uint64]int64{}
)

func main(cur realm) {
	setup(cur)
	createOrders(cur)
	runRoundsUntilEveryOrderEnds(cur)
	claimFrozenAmounts(cur)
	checkFinalEscrow()

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 200)
	println()
}

func createOrders(cur realm) {
	println("[SCENARIO] 1. Six orders with 1..6 rounds; a late 2-round order joins before round 3")

	for i := 0; i < 6; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(1000+i*517), int64(i+1)))
	}

	println()
}

func runRoundsUntilEveryOrderEnds(cur realm) {
	println("[SCENARIO] 2. Each round: ended orders stop selling and their claim freezes")

	g := h.ModelGroup(groupID)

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

		orderAmount := h.MustGroup(dca.GetGroup(groupID)).OrderAmount()
		h.Eq(before-ended, orderAmount)
		h.Info(ufmt.Sprintf("Round %d: group orderAmount %d FOO -> %d FOO (ended orders sold %d FOO per round)", round, before, orderAmount, ended))

		for id, amount := range frozen {
			if h.OrderExists(id) {
				h.Eq(amount, dca.GetClaimableAmount(id))
			}
		}

		for _, o := range orders {
			if o.End == round {
				frozen[o.ID] = dca.GetClaimableAmount(o.ID)
				h.Info(ufmt.Sprintf("Order #%d ended at round %d: claimable frozen at %d BAR", o.ID, round, frozen[o.ID]))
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
	println()
}

func claimFrozenAmounts(cur realm) {
	println("[SCENARIO] 3. Remaining orders claim their frozen amounts")

	for _, o := range orders {
		if o.Active {
			h.Eq(frozen[o.ID], h.Claim(0, cur, o))
		}

		h.Info(ufmt.Sprintf("Order #%d: %d FOO per round for %d rounds, paid %d BAR (pro-rata floor %d BAR)", o.ID, o.Ape, o.Rounds, o.Paid, o.FloorSum))
	}

	println()
}

func checkFinalEscrow() {
	println("[SCENARIO] 4. Final escrow: no input left, BAR dust only")

	g := h.ModelGroup(groupID)
	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	h.Ok(dust <= int64(len(orders)), "dust at most one unit per order")
	h.Eq(int64(0), h.MustGroup(dca.GetGroup(groupID)).ActiveOrderCount())
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow", g.TotalOut, h.TotalPaid(h.BarPath), dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 200 bps
//
// [SCENARIO] 1. Six orders with 1..6 rounds; a late 2-round order joins before round 3
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1, deposit 1000 FOO, next round at 1234567920
//     logs    : rounds 1
//     escrow  : 1000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1517 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 3034 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 4034 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2034 FOO per round, 3 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-3, deposit 6102 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 10136 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2551 FOO per round, 4 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 1-4, deposit 10204 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 20340 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3068 FOO per round, 5 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 1-5, deposit 15340 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 35680 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3585 FOO per round, 6 rounds
//     order   : #6 in FOO>BAR:60:0, rounds 1-6, deposit 21510 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 57190 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Each round: ended orders stop selling and their claim freezes
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13755, amountOutMin 13720
//     round   : 1, sold 13755 FOO, swap out 13720 BAR, router fee 20 BAR, execution fee 274 BAR
//     orders  : receive 13446 BAR, next round at 1234567980
//     escrow  : 43435 FOO, 13446 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1: group orderAmount 13755 FOO -> 12755 FOO (ended orders sold 1000 FOO per round)
// [INFO] Order #1 ended at round 1: claimable frozen at 977 BAR
// [INFO] Claim order #1 by keeper
//     paid    : 977 BAR to user0, 977 BAR claimed in total, completed
//     escrow  : 43435 FOO, 12469 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 12755, amountOutMin 12708
//     round   : 2, sold 12755 FOO, swap out 12708 BAR, router fee 19 BAR, execution fee 254 BAR
//     orders  : receive 12454 BAR, next round at 1234568040
//     escrow  : 30680 FOO, 24923 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2: group orderAmount 12755 FOO -> 11238 FOO (ended orders sold 1517 FOO per round)
// [INFO] Order #2 ended at round 2: claimable frozen at 2964 BAR
// [INFO] CreateOrder by late
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3333 FOO per round, 2 rounds
//     order   : #7 in FOO>BAR:60:0, rounds 3-4, deposit 6666 FOO, next round at 1234568040
//     logs    : rounds 3-4
//     escrow  : 37346 FOO, 24923 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 14571, amountOutMin 14503
//     round   : 3, sold 14571 FOO, swap out 14503 BAR, router fee 21 BAR, execution fee 290 BAR
//     orders  : receive 14213 BAR, next round at 1234568100
//     escrow  : 22775 FOO, 39136 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3: group orderAmount 14571 FOO -> 12537 FOO (ended orders sold 2034 FOO per round)
// [INFO] Order #3 ended at round 3: claimable frozen at 5958 BAR
// [INFO] Claim order #3 by keeper
//     paid    : 5958 BAR to user2, 5958 BAR claimed in total, completed
//     escrow  : 22775 FOO, 33178 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 12537, amountOutMin 12465
//     round   : 4, sold 12537 FOO, swap out 12465 BAR, router fee 18 BAR, execution fee 249 BAR
//     orders  : receive 12216 BAR, next round at 1234568160
//     escrow  : 10238 FOO, 45394 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4: group orderAmount 12537 FOO -> 6653 FOO (ended orders sold 5884 FOO per round)
// [INFO] Order #4 ended at round 4: claimable frozen at 9958 BAR
// [INFO] Order #7 ended at round 4: claimable frozen at 6498 BAR
// [INFO] Claim order #7 by keeper
//     paid    : 6498 BAR to late, 6498 BAR claimed in total, completed
//     escrow  : 10238 FOO, 38896 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 6653, amountOutMin 6610
//     round   : 5, sold 6653 FOO, swap out 6610 BAR, router fee 9 BAR, execution fee 132 BAR
//     orders  : receive 6478 BAR, next round at 1234568220
//     escrow  : 3585 FOO, 45374 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5: group orderAmount 6653 FOO -> 3585 FOO (ended orders sold 3068 FOO per round)
// [INFO] Order #5 ended at round 5: claimable frozen at 14964 BAR
// [INFO] Claim order #5 by keeper
//     paid    : 14964 BAR to user4, 14964 BAR claimed in total, completed
//     escrow  : 3585 FOO, 30410 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3585, amountOutMin 3560
//     round   : 6, sold 3585 FOO, swap out 3560 BAR, router fee 5 BAR, execution fee 71 BAR
//     orders  : receive 3489 BAR, next round at 1234568280
//     escrow  : 0 FOO, 33899 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6: group orderAmount 3585 FOO -> 0 FOO (ended orders sold 3585 FOO per round)
// [INFO] Order #6 ended at round 6: claimable frozen at 20974 BAR
//
// [SCENARIO] 3. Remaining orders claim their frozen amounts
// [INFO] Order #1: 1000 FOO per round for 1 rounds, paid 977 BAR (pro-rata floor 977 BAR)
// [INFO] Claim order #2 by keeper
//     paid    : 2964 BAR to user1, 2964 BAR claimed in total, completed
//     escrow  : 0 FOO, 30935 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #2: 1517 FOO per round for 2 rounds, paid 2964 BAR (pro-rata floor 2963 BAR)
// [INFO] Order #3: 2034 FOO per round for 3 rounds, paid 5958 BAR (pro-rata floor 5958 BAR)
// [INFO] Claim order #4 by keeper
//     paid    : 9958 BAR to user3, 9958 BAR claimed in total, completed
//     escrow  : 0 FOO, 20977 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #4: 2551 FOO per round for 4 rounds, paid 9958 BAR (pro-rata floor 9956 BAR)
// [INFO] Order #5: 3068 FOO per round for 5 rounds, paid 14964 BAR (pro-rata floor 14962 BAR)
// [INFO] Claim order #6 by keeper
//     paid    : 20974 BAR to user5, 20974 BAR claimed in total, completed
//     escrow  : 0 FOO, 3 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #6: 3585 FOO per round for 6 rounds, paid 20974 BAR (pro-rata floor 20972 BAR)
// [INFO] Order #7: 3333 FOO per round for 2 rounds, paid 6498 BAR (pro-rata floor 6498 BAR)
//
// [SCENARIO] 4. Final escrow: no input left, BAR dust only
// [INFO] Total: orders received 62296 BAR, owners were paid 62293 BAR, 3 BAR dust stays in escrow
//
// [SCENARIO] done
