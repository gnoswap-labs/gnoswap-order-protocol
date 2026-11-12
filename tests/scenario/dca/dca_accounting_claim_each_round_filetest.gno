// PKGPATH: gno.land/r/demo/main

// DCA order - every owner claims after every round. Each claim pays exactly
// the output accrued since the previous claim, net of the order's execution
// fee on its cumulative gross output (so per-claim rounding cannot shrink
// the fee), and releases each execution log once its three rounds executed.
// A second claim in the same round pays, charges, and releases nothing, and
// a third party may trigger a claim (the output still goes to the owner).
// The claims' fees stay pending until the next round forwards them to
// protocol_fee.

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
	println("[SCENARIO] 2. After every round each owner claims its accrued output, net of its fee")

	g := h.ModelGroup(groupID)
	feeLastRound := int64(0)

	totalOut, totalPaid, totalFee := int64(0), int64(0), int64(0)

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)

		// The round forwards the fees the previous round's claims left pending.
		forwarded := h.TotalForwarded(h.BarPath)
		h.Eq(feeLastRound, h.PendingExecutionFee(h.BarPath))
		_, out := h.Execute(0, cur, groupID)
		h.Eq(forwarded+feeLastRound, h.TotalForwarded(h.BarPath))
		h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))

		paidRound := int64(0)
		feeRound := int64(0)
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

			// The fee is the fee of the lifetime gross output less the fee
			// already charged: floor((paidGross + gross) * 300 / 10000) -
			// floor(paidGross * 300 / 10000).
			paidGross := o.Paid + o.Fee
			gross := o.OwedGross()
			wantFee := (paidGross+gross)*300/h.BPS - paidGross*300/h.BPS
			feeBefore := o.Fee

			got := h.Claim(0, cur, o)
			h.Eq(gross-wantFee, got)
			h.Eq(feeBefore+wantFee, o.Fee)
			h.Eq(ownerBefore+got, h.BalanceOf(h.BarPath, o.Owner))
			h.Eq(int64(0), h.BalanceOf(h.BarPath, stranger.Address()))

			paidRound += got
			feeRound += wantFee

			// A second claim in the same round pays, charges, and releases nothing.
			if o.Active {
				h.Eq(o.LogCount(), h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount())
				debt := h.MustOrder(dca.GetOrder(o.ID)).DebtX128().ToString()
				fee := o.Fee
				h.Eq(int64(0), h.Claim(0, cur, o))
				h.Eq(debt, h.MustOrder(dca.GetOrder(o.ID)).DebtX128().ToString())
				h.Eq(fee, o.Fee)
			}
		}

		// A claim may also pay the remainder carried from earlier rounds,
		// so only the running totals are bounded: each order holds back
		// less than one unit.
		totalPaid += paidRound
		totalFee += feeRound
		h.Ok(totalPaid+totalFee <= totalOut && totalOut-totalPaid-totalFee <= int64(len(orders)),
			"claims and fees take the output so far minus dust")
		h.Eq(feeRound, h.PendingExecutionFee(h.BarPath))
		feeLastRound = feeRound
		h.Info(ufmt.Sprintf("Round %d settled: orders received %d BAR, owners claimed %d BAR, %d BAR execution fee pending",
			g.Round, out, paidRound, feeRound))
	}

	println()
}

func checkSettlement() {
	println("[SCENARIO] 3. Every order completed; per-order totals match the pro-rata split")

	g := h.ModelGroup(groupID)

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		// Per-claim fees add up to the fee of the lifetime gross output.
		h.Eq((o.Paid+o.Fee)*300/h.BPS, o.Fee)
		h.Info(ufmt.Sprintf("Order #%d: paid %d BAR and %d BAR execution fee in %d claims (pro-rata floor %d BAR)",
			o.ID, o.Paid, o.Fee, o.Settled, o.FloorSum))
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	// The last round's claim fees are still pending; no round follows them.
	pending := h.PendingExecutionFee(h.BarPath)
	h.Eq(h.TotalCharged(h.BarPath)-h.TotalForwarded(h.BarPath), pending)

	dust := h.Escrow(h.BarPath) - pending
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath)-h.TotalCharged(h.BarPath), dust)
	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR execution fee forwarded, %d BAR pending, %d BAR dust stays in escrow",
		g.TotalOut, h.TotalPaid(h.BarPath), h.TotalForwarded(h.BarPath), pending, dust))
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 300 bps
//
// [SCENARIO] 1. Four orders, different sizes and lengths
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 5 rounds, execution fee 300 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-5, deposit 5000 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 5000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3333 FOO per round, 3 rounds, execution fee 300 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 9999 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 14999 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 7 FOO per round, 4 rounds, execution fee 300 bps
//     order   : #3 in FOO>BAR:60:0, rounds 1-4, deposit 28 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 15027 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 25000 FOO per round, 2 rounds, execution fee 300 bps
//     order   : #4 in FOO>BAR:60:0, rounds 1-2, deposit 50000 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 65027 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] 2. After every round each owner claims exactly the new output, net of its fee
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 29340, amountOutMin 29291
//     round   : 1, sold 29340 FOO, swap out 29291 BAR, max order fee rate 300 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 29291 BAR before their execution fees, next round at 1234567980
//     escrow  : 35687 FOO, 29291 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 969 BAR to user0, 969 BAR claimed in total, execution fee 29 BAR at 300 bps, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 35687 FOO, 28322 BAR, pending execution fee 0 FOO / 29 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 969 BAR claimed in total, execution fee 29 BAR at 300 bps, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 35687 FOO, 28322 BAR, pending execution fee 0 FOO / 29 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 3228 BAR to user1, 3228 BAR claimed in total, execution fee 99 BAR at 300 bps, active
//     logs    : rounds 1-3
//     escrow  : 35687 FOO, 25094 BAR, pending execution fee 0 FOO / 128 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 0 BAR to user1, 3228 BAR claimed in total, execution fee 99 BAR at 300 bps, active
//     logs    : rounds 1-3
//     escrow  : 35687 FOO, 25094 BAR, pending execution fee 0 FOO / 128 BAR
// [INFO] Claim order #3 by user2
//     paid    : 6 BAR to user2, 6 BAR claimed in total, execution fee 0 BAR at 300 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 35687 FOO, 25088 BAR, pending execution fee 0 FOO / 128 BAR
// [INFO] Claim order #3 by user2
//     paid    : 0 BAR to user2, 6 BAR claimed in total, execution fee 0 BAR at 300 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 35687 FOO, 25088 BAR, pending execution fee 0 FOO / 128 BAR
// [INFO] Claim order #4 by user3
//     paid    : 24210 BAR to user3, 24210 BAR claimed in total, execution fee 748 BAR at 300 bps, active
//     logs    : rounds 1-2
//     escrow  : 35687 FOO, 878 BAR, pending execution fee 0 FOO / 876 BAR
// [INFO] Claim order #4 by user3
//     paid    : 0 BAR to user3, 24210 BAR claimed in total, execution fee 748 BAR at 300 bps, active
//     logs    : rounds 1-2
//     escrow  : 35687 FOO, 878 BAR, pending execution fee 0 FOO / 876 BAR
// [INFO] Round 1 settled: orders received 29291 BAR, owners claimed 28413 BAR, 876 BAR execution fee pending
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 29340, amountOutMin 29223
//     round   : 2, sold 29340 FOO, swap out 29223 BAR, max order fee rate 300 bps, pending execution fee forwarded 876 BAR
//     orders  : receive 29223 BAR before their execution fees, next round at 1234568040
//     escrow  : 6347 FOO, 29225 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 966 BAR to user0, 1935 BAR claimed in total, execution fee 59 BAR at 300 bps, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 6347 FOO, 28259 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 1935 BAR claimed in total, execution fee 59 BAR at 300 bps, active
//     logs    : rounds 1-3, 4-5
//     escrow  : 6347 FOO, 28259 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 3219 BAR to user1, 6447 BAR claimed in total, execution fee 199 BAR at 300 bps, active
//     logs    : rounds 1-3
//     escrow  : 6347 FOO, 25040 BAR, pending execution fee 0 FOO / 130 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 0 BAR to user1, 6447 BAR claimed in total, execution fee 199 BAR at 300 bps, active
//     logs    : rounds 1-3
//     escrow  : 6347 FOO, 25040 BAR, pending execution fee 0 FOO / 130 BAR
// [INFO] Claim order #3 by user2
//     paid    : 6 BAR to user2, 12 BAR claimed in total, execution fee 0 BAR at 300 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 6347 FOO, 25034 BAR, pending execution fee 0 FOO / 130 BAR
// [INFO] Claim order #3 by user2
//     paid    : 0 BAR to user2, 12 BAR claimed in total, execution fee 0 BAR at 300 bps, active
//     logs    : rounds 1-3, 4
//     escrow  : 6347 FOO, 25034 BAR, pending execution fee 0 FOO / 130 BAR
// [INFO] Claim order #4 by user3
//     paid    : 24153 BAR to user3, 48363 BAR claimed in total, execution fee 1495 BAR at 300 bps, completed
//     escrow  : 6347 FOO, 881 BAR, pending execution fee 0 FOO / 877 BAR
// [INFO] Round 2 settled: orders received 29223 BAR, owners claimed 28344 BAR, 877 BAR execution fee pending
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4340, amountOutMin 4316
//     round   : 3, sold 4340 FOO, swap out 4316 BAR, max order fee rate 300 bps, pending execution fee forwarded 877 BAR
//     orders  : receive 4316 BAR before their execution fees, next round at 1234568100
//     escrow  : 2007 FOO, 4320 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 964 BAR to user0, 2899 BAR claimed in total, execution fee 89 BAR at 300 bps, active
//     logs    : rounds 4-5
//     escrow  : 2007 FOO, 3356 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 2899 BAR claimed in total, execution fee 89 BAR at 300 bps, active
//     logs    : rounds 4-5
//     escrow  : 2007 FOO, 3356 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Claim order #2 by stranger
//     paid    : 3215 BAR to user1, 9662 BAR claimed in total, execution fee 298 BAR at 300 bps, completed
//     escrow  : 2007 FOO, 141 BAR, pending execution fee 0 FOO / 129 BAR
// [INFO] Claim order #3 by user2
//     paid    : 6 BAR to user2, 18 BAR claimed in total, execution fee 0 BAR at 300 bps, active
//     logs    : rounds 4
//     escrow  : 2007 FOO, 135 BAR, pending execution fee 0 FOO / 129 BAR
// [INFO] Claim order #3 by user2
//     paid    : 0 BAR to user2, 18 BAR claimed in total, execution fee 0 BAR at 300 bps, active
//     logs    : rounds 4
//     escrow  : 2007 FOO, 135 BAR, pending execution fee 0 FOO / 129 BAR
// [INFO] Round 3 settled: orders received 4316 BAR, owners claimed 4185 BAR, 129 BAR execution fee pending
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1007, amountOutMin 1000
//     round   : 4, sold 1007 FOO, swap out 1000 BAR, max order fee rate 300 bps, pending execution fee forwarded 129 BAR
//     orders  : receive 1000 BAR before their execution fees, next round at 1234568160
//     escrow  : 1000 FOO, 1006 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 963 BAR to user0, 3862 BAR claimed in total, execution fee 119 BAR at 300 bps, active
//     logs    : rounds 4-5
//     escrow  : 1000 FOO, 43 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Claim order #1 by user0
//     paid    : 0 BAR to user0, 3862 BAR claimed in total, execution fee 119 BAR at 300 bps, active
//     logs    : rounds 4-5
//     escrow  : 1000 FOO, 43 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Claim order #3 by user2
//     paid    : 6 BAR to user2, 24 BAR claimed in total, execution fee 0 BAR at 300 bps, completed
//     escrow  : 1000 FOO, 37 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Round 4 settled: orders received 1000 BAR, owners claimed 969 BAR, 30 BAR execution fee pending
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1000, amountOutMin 993
//     round   : 5, sold 1000 FOO, swap out 993 BAR, max order fee rate 300 bps, pending execution fee forwarded 30 BAR
//     orders  : receive 993 BAR before their execution fees, next round at 1234568220
//     escrow  : 0 FOO, 1000 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #1 by user0
//     paid    : 962 BAR to user0, 4824 BAR claimed in total, execution fee 149 BAR at 300 bps, completed
//     escrow  : 0 FOO, 38 BAR, pending execution fee 0 FOO / 30 BAR
// [INFO] Round 5 settled: orders received 993 BAR, owners claimed 962 BAR, 30 BAR execution fee pending
//
// [SCENARIO] 3. Every order completed; per-order totals match the pro-rata split
// [INFO] Order #1: paid 4824 BAR and 149 BAR execution fee in 5 claims (pro-rata floor 4974 BAR)
// [INFO] Order #2: paid 9662 BAR and 298 BAR execution fee in 3 claims (pro-rata floor 9960 BAR)
// [INFO] Order #3: paid 24 BAR and 0 BAR execution fee in 4 claims (pro-rata floor 24 BAR)
// [INFO] Order #4: paid 48363 BAR and 1495 BAR execution fee in 2 claims (pro-rata floor 49858 BAR)
// [INFO] Total: orders received 64823 BAR, owners were paid 62873 BAR, 1912 BAR execution fee forwarded, 30 BAR pending, 8 BAR dust stays in escrow
//
// [SCENARIO] done
