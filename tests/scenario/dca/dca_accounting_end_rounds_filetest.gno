// PKGPATH: gno.land/r/demo/main

// DCA order - orders of one group end at different rounds. At each end the
// order stops selling (group orderAmount drops by exactly its amount), its
// claimable output (net of its execution fee) freezes at the end-round
// snapshot, and it is paid exactly; the fees go to protocol_fee and the
// final escrow holds only rounding dust.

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
	checkFinalEscrow(cur)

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
				// Nothing was paid yet: the fee is floor(gross * 200 / 10000).
				gross := o.OwedGross()
				h.Eq(gross-gross*200/h.BPS, frozen[o.ID])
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

		h.Eq((o.Paid+o.Fee)*200/h.BPS, o.Fee)
		h.Info(ufmt.Sprintf("Order #%d: %d FOO per round for %d rounds, paid %d BAR after a %d BAR execution fee (pro-rata floor %d BAR)",
			o.ID, o.Ape, o.Rounds, o.Paid, o.Fee, o.FloorSum))
	}

	println()
}

func checkFinalEscrow(cur realm) {
	println("[SCENARIO] 4. Final escrow: no input left; once the pending fee is collected, BAR dust only")

	g := h.ModelGroup(groupID)
	h.Eq(int64(0), h.Escrow(h.FooPath))

	// The claims after the last round left their execution fees pending.
	pending := h.PendingExecutionFee(h.BarPath)
	h.Ok(pending > 0, "the final claims' execution fees are pending")
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath)-h.TotalForwarded(h.BarPath), h.Escrow(h.BarPath))

	testing.SetRealm(h.KeeperRealm)
	forwarded, left := h.CollectPending(0, cur, h.BarPath)
	h.Eq(pending, forwarded)
	h.Eq(int64(0), left)
	h.Eq(h.TotalCharged(h.BarPath), h.TotalForwarded(h.BarPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath)-h.TotalCharged(h.BarPath), dust)
	h.Ok(dust <= int64(len(orders)), "dust at most one unit per order")
	h.Eq(int64(0), h.MustGroup(dca.GetGroup(groupID)).ActiveOrderCount())
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, protocol_fee got %d BAR execution fee, %d BAR dust stays in escrow",
		g.TotalOut, h.TotalPaid(h.BarPath), h.TotalForwarded(h.BarPath), dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 200 bps
//
// [SCENARIO] 1. Six orders with 1..6 rounds; a late 2-round order joins before round 3
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds, execution fee 200 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1, deposit 1000 FOO, next round at 1234567920
//     logs    : rounds 1
//     escrow  : 1000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1517 FOO per round, 2 rounds, execution fee 200 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-2, deposit 3034 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 4034 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2034 FOO per round, 3 rounds, execution fee 200 bps
//     order   : #3 in FOO>BAR:60:0, rounds 1-3, deposit 6102 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 10136 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2551 FOO per round, 4 rounds, execution fee 200 bps
//     order   : #4 in FOO>BAR:60:0, rounds 1-4, deposit 10204 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 20340 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3068 FOO per round, 5 rounds, execution fee 200 bps
//     order   : #5 in FOO>BAR:60:0, rounds 1-5, deposit 15340 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 35680 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3585 FOO per round, 6 rounds, execution fee 200 bps
//     order   : #6 in FOO>BAR:60:0, rounds 1-6, deposit 21510 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-6
//     escrow  : 57190 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. Each round: ended orders stop selling and their claim freezes
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 13755, amountOutMin 13740
//     round   : 1, sold 13755 FOO, swap out 13740 BAR, max order fee rate 200 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 13740 BAR before their execution fees, next round at 1234567980
//     escrow  : 43435 FOO, 13740 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1: group orderAmount 13755 FOO -> 12755 FOO (ended orders sold 1000 FOO per round)
// [INFO] Order #1 ended at round 1: claimable frozen at 979 BAR
// [INFO] Claim order #1 by keeper
//     paid    : 979 BAR to user0, 979 BAR claimed in total, execution fee 19 BAR at 200 bps, completed
//     escrow  : 43435 FOO, 12761 BAR, pending execution fee 0 FOO / 19 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 12755, amountOutMin 12727
//     round   : 2, sold 12755 FOO, swap out 12727 BAR, max order fee rate 200 bps, pending execution fee forwarded 19 BAR
//     orders  : receive 12727 BAR before their execution fees, next round at 1234568040
//     escrow  : 30680 FOO, 25469 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2: group orderAmount 12755 FOO -> 11238 FOO (ended orders sold 1517 FOO per round)
// [INFO] Order #2 ended at round 2: claimable frozen at 2969 BAR
// [INFO] CreateOrder by late
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3333 FOO per round, 2 rounds, execution fee 200 bps
//     order   : #7 in FOO>BAR:60:0, rounds 3-4, deposit 6666 FOO, next round at 1234568040
//     logs    : rounds 3-4
//     escrow  : 37346 FOO, 25469 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 14571, amountOutMin 14524
//     round   : 3, sold 14571 FOO, swap out 14524 BAR, max order fee rate 200 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 14524 BAR before their execution fees, next round at 1234568100
//     escrow  : 22775 FOO, 39993 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3: group orderAmount 14571 FOO -> 12537 FOO (ended orders sold 2034 FOO per round)
// [INFO] Order #3 ended at round 3: claimable frozen at 5967 BAR
// [INFO] Claim order #3 by keeper
//     paid    : 5967 BAR to user2, 5967 BAR claimed in total, execution fee 121 BAR at 200 bps, completed
//     escrow  : 22775 FOO, 34026 BAR, pending execution fee 0 FOO / 121 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 12537, amountOutMin 12483
//     round   : 4, sold 12537 FOO, swap out 12483 BAR, max order fee rate 200 bps, pending execution fee forwarded 121 BAR
//     orders  : receive 12483 BAR before their execution fees, next round at 1234568160
//     escrow  : 10238 FOO, 46388 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4: group orderAmount 12537 FOO -> 6653 FOO (ended orders sold 5884 FOO per round)
// [INFO] Order #4 ended at round 4: claimable frozen at 9973 BAR
// [INFO] Order #7 ended at round 4: claimable frozen at 6508 BAR
// [INFO] Claim order #7 by keeper
//     paid    : 6508 BAR to late, 6508 BAR claimed in total, execution fee 132 BAR at 200 bps, completed
//     escrow  : 10238 FOO, 39880 BAR, pending execution fee 0 FOO / 132 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 6653, amountOutMin 6619
//     round   : 5, sold 6653 FOO, swap out 6619 BAR, max order fee rate 200 bps, pending execution fee forwarded 132 BAR
//     orders  : receive 6619 BAR before their execution fees, next round at 1234568220
//     escrow  : 3585 FOO, 46367 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5: group orderAmount 6653 FOO -> 3585 FOO (ended orders sold 3068 FOO per round)
// [INFO] Order #5 ended at round 5: claimable frozen at 14986 BAR
// [INFO] Claim order #5 by keeper
//     paid    : 14986 BAR to user4, 14986 BAR claimed in total, execution fee 305 BAR at 200 bps, completed
//     escrow  : 3585 FOO, 31381 BAR, pending execution fee 0 FOO / 305 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3585, amountOutMin 3565
//     round   : 6, sold 3585 FOO, swap out 3565 BAR, max order fee rate 200 bps, pending execution fee forwarded 305 BAR
//     orders  : receive 3565 BAR before their execution fees, next round at 1234568280
//     escrow  : 0 FOO, 34641 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6: group orderAmount 3585 FOO -> 0 FOO (ended orders sold 3585 FOO per round)
// [INFO] Order #6 ended at round 6: claimable frozen at 21004 BAR
//
// [SCENARIO] 3. Remaining orders claim their frozen amounts
// [INFO] Order #1: 1000 FOO per round for 1 rounds, paid 979 BAR after a 19 BAR execution fee (pro-rata floor 998 BAR)
// [INFO] Claim order #2 by keeper
//     paid    : 2969 BAR to user1, 2969 BAR claimed in total, execution fee 60 BAR at 200 bps, completed
//     escrow  : 0 FOO, 31672 BAR, pending execution fee 0 FOO / 60 BAR
// [INFO] Order #2: 1517 FOO per round for 2 rounds, paid 2969 BAR after a 60 BAR execution fee (pro-rata floor 3028 BAR)
// [INFO] Order #3: 2034 FOO per round for 3 rounds, paid 5967 BAR after a 121 BAR execution fee (pro-rata floor 6087 BAR)
// [INFO] Claim order #4 by keeper
//     paid    : 9973 BAR to user3, 9973 BAR claimed in total, execution fee 203 BAR at 200 bps, completed
//     escrow  : 0 FOO, 21699 BAR, pending execution fee 0 FOO / 263 BAR
// [INFO] Order #4: 2551 FOO per round for 4 rounds, paid 9973 BAR after a 203 BAR execution fee (pro-rata floor 10175 BAR)
// [INFO] Order #5: 3068 FOO per round for 5 rounds, paid 14986 BAR after a 305 BAR execution fee (pro-rata floor 15289 BAR)
// [INFO] Claim order #6 by keeper
//     paid    : 21004 BAR to user5, 21004 BAR claimed in total, execution fee 428 BAR at 200 bps, completed
//     escrow  : 0 FOO, 695 BAR, pending execution fee 0 FOO / 691 BAR
// [INFO] Order #6: 3585 FOO per round for 6 rounds, paid 21004 BAR after a 428 BAR execution fee (pro-rata floor 21431 BAR)
// [INFO] Order #7: 3333 FOO per round for 2 rounds, paid 6508 BAR after a 132 BAR execution fee (pro-rata floor 6640 BAR)
//
// [SCENARIO] 4. Final escrow: no input left; once the pending fee is collected, BAR dust only
// [INFO] CollectPendingExecutionFee BAR by keeper
//     fee     : forwarded 691 BAR, pending 0 BAR
//     escrow  : 0 FOO, 4 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: orders received 63658 BAR, owners were paid 62386 BAR, protocol_fee got 1268 BAR execution fee, 4 BAR dust stays in escrow
//
// [SCENARIO] done
