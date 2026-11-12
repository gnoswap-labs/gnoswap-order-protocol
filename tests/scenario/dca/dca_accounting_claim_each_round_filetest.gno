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

var (
	groupID = h.FooBar(h.Minute)

	orders   []*h.Order
	users    []runtime.Realm
	stranger runtime.Realm
)

func main(cur realm) {
	setup(cur)
	createOrders(cur)
	claimAfterEveryRound(cur)
	checkSettlement()

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 300)
	println()
}

func createOrders(cur realm) {
	println("[SCENARIO] 1. Four orders, different sizes and lengths")

	apes := []int64{1000, 3333, 7, 25_000}
	counts := []int64{5, 3, 4, 2}

	for i := range apes {
		users = append(users, h.User(ufmt.Sprintf("user%d", i)))
		testing.SetRealm(users[i])
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i]))
	}

	stranger = h.User("stranger")

	println()
}

func claimAfterEveryRound(cur realm) {
	println("[SCENARIO] 2. After every round each owner claims its accrued output")

	g := h.ModelGroup(groupID)

	totalOut, totalPaid := int64(0), int64(0)

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		_, out := h.Execute(0, cur, groupID)
		paidRound := int64(0)
		totalOut += out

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

		// A claim may also pay the remainder carried from earlier rounds,
		// so only the running totals are bounded: each order holds back
		// less than one unit.
		totalPaid += paidRound
		h.Ok(totalPaid <= totalOut && totalOut-totalPaid <= int64(len(orders)), "claims pay the output so far minus dust")
		h.Info(ufmt.Sprintf("Round %d settled: orders received %d BAR, owners claimed %d BAR", g.Round, out, paidRound))
	}

	println()
}

func checkSettlement() {
	println("[SCENARIO] 3. Every order completed; per-order totals match the pro-rata split")

	g := h.ModelGroup(groupID)

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		h.Info(ufmt.Sprintf("Order #%d: paid %d BAR in %d claims (pro-rata floor %d BAR)", o.ID, o.Paid, o.Settled, o.FloorSum))
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow", g.TotalOut, h.TotalPaid(h.BarPath), dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 300 bps
//
// [SCENARIO] 1. Four orders, different sizes and lengths
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 5 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-5, deposit 5000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 5000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3333 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 9999 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 14999 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 7 FOO per round, 4 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-4, deposit 28 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 15027 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 25000 FOO per round, 2 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 1-2, deposit 50000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 65027 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. After every round each owner claims its accrued output
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 29340, amountOutMin 29291
//     round   : 1, sold 29340 FOO, swap out 29291 BAR, execution fee 878 BAR
//     orders  : receive 28413 BAR, next round at 1234567980
//     escrow  : 35687 FOO, 28413 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 968 BAR to user0, 968 BAR claimed in total, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 35687 FOO, 27445 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 968 BAR claimed in total, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 35687 FOO, 27445 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 3227 BAR to user1, 3227 BAR claimed in total, active
//     logs    : rounds 1-3
//     escrow  : 35687 FOO, 24218 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 0 BAR to user1, 3227 BAR claimed in total, active
//     logs    : rounds 1-3
//     escrow  : 35687 FOO, 24218 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 6 BAR to user2, 6 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 35687 FOO, 24212 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 0 BAR to user2, 6 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 35687 FOO, 24212 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #4 by user3
//     paid    : 24210 BAR to user3, 24210 BAR claimed in total, active
//     logs    : rounds 1-2
//     escrow  : 35687 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #4 by user3
//     paid    : 0 BAR to user3, 24210 BAR claimed in total, active
//     logs    : rounds 1-2
//     escrow  : 35687 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1 settled: orders received 28413 BAR, owners claimed 28411 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 29340, amountOutMin 29223
//     round   : 2, sold 29340 FOO, swap out 29223 BAR, execution fee 876 BAR
//     orders  : receive 28347 BAR, next round at 1234568040
//     escrow  : 6347 FOO, 28349 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 966 BAR to user0, 1934 BAR claimed in total, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 6347 FOO, 27383 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 1934 BAR claimed in total, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 6347 FOO, 27383 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 3220 BAR to user1, 6447 BAR claimed in total, active
//     logs    : rounds 1-3
//     escrow  : 6347 FOO, 24163 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 0 BAR to user1, 6447 BAR claimed in total, active
//     logs    : rounds 1-3
//     escrow  : 6347 FOO, 24163 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 7 BAR to user2, 13 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 6347 FOO, 24156 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 0 BAR to user2, 13 BAR claimed in total, active
//     logs    : rounds 1-3, 4
//     escrow  : 6347 FOO, 24156 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #4 by user3
//     paid    : 24154 BAR to user3, 48364 BAR claimed in total, completed
//     escrow  : 6347 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2 settled: orders received 28347 BAR, owners claimed 28347 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4340, amountOutMin 4316
//     round   : 3, sold 4340 FOO, swap out 4316 BAR, execution fee 129 BAR
//     orders  : receive 4187 BAR, next round at 1234568100
//     escrow  : 2007 FOO, 4189 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 965 BAR to user0, 2899 BAR claimed in total, active
//     logs    : rounds 4-5
//     escrow  : 2007 FOO, 3224 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 2899 BAR claimed in total, active
//     logs    : rounds 4-5
//     escrow  : 2007 FOO, 3224 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 3216 BAR to user1, 9663 BAR claimed in total, completed
//     escrow  : 2007 FOO, 8 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 7 BAR to user2, 20 BAR claimed in total, active
//     logs    : rounds 4
//     escrow  : 2007 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 0 BAR to user2, 20 BAR claimed in total, active
//     logs    : rounds 4
//     escrow  : 2007 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3 settled: orders received 4187 BAR, owners claimed 4188 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1007, amountOutMin 1000
//     round   : 4, sold 1007 FOO, swap out 1000 BAR, execution fee 30 BAR
//     orders  : receive 970 BAR, next round at 1234568160
//     escrow  : 1000 FOO, 971 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 963 BAR to user0, 3862 BAR claimed in total, active
//     logs    : rounds 4-5
//     escrow  : 1000 FOO, 8 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 3862 BAR claimed in total, active
//     logs    : rounds 4-5
//     escrow  : 1000 FOO, 8 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #3 by user2
//     paid    : 7 BAR to user2, 27 BAR claimed in total, completed
//     escrow  : 1000 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4 settled: orders received 970 BAR, owners claimed 970 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 993
//     round   : 5, sold 1000 FOO, swap out 993 BAR, execution fee 29 BAR
//     orders  : receive 964 BAR, next round at 1234568220
//     escrow  : 0 FOO, 965 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 964 BAR to user0, 4826 BAR claimed in total, completed
//     escrow  : 0 FOO, 1 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5 settled: orders received 964 BAR, owners claimed 964 BAR
//
// [SCENARIO] 3. Every order completed; per-order totals match the pro-rata split
// [INFO] Order #1: paid 4826 BAR in 5 claims (pro-rata floor 4825 BAR)
// [INFO] Order #2: paid 9663 BAR in 3 claims (pro-rata floor 9662 BAR)
// [INFO] Order #3: paid 27 BAR in 4 claims (pro-rata floor 24 BAR)
// [INFO] Order #4: paid 48364 BAR in 2 claims (pro-rata floor 48363 BAR)
// [INFO] Total: orders received 62881 BAR, owners were paid 62880 BAR, 1 BAR dust stays in escrow
//
// [SCENARIO] done
