// PKGPATH: gno.land/r/demo/main

// DCA order - rounds run without any claim; afterwards a single
// ClaimGroupOrders pass (and, for an hourly group, one Claim per order by a
// third party) pays everything accrued exactly, net of each order's
// execution fee, completes and deletes every order, and releases every
// execution log. The fees stay pending until the next BAR-output round
// forwards them to protocol_fee. An order joining the idle group while ended
// orders are still unclaimed does not share their rounds.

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
	hourID  = h.FooBar(h.Hour)

	orders []*h.Order
)

func main(cur realm) {
	setup(cur)
	runRoundsWithoutClaims(cur)
	restartIdleGroup(cur)
	claimEveryOrderInOnePage(cur)
	claimHourlyOrdersByThirdParty(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 75)
	println()
}

func runRoundsWithoutClaims(cur realm) {
	println("[SCENARIO] 1. Eight orders (two join late) run every round, nobody claims")

	for i := 0; i < 6; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(800+i*997), int64(2+i%4)))
	}

	g := h.ModelGroup(groupID)
	for g.OrderAmount() > 0 {
		if g.Round == 2 {
			for i := 6; i < 8; i++ {
				testing.SetRealm(h.User(ufmt.Sprintf("user%d", i)))
				orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, int64(2100+i), 3))
			}
		}

		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		h.Execute(0, cur, groupID)
	}

	h.Eq(uint64(5), g.Round)

	for _, o := range orders {
		h.Eq(int64(0), h.BalanceOf(h.BarPath, o.Owner))
		h.Eq(int64(o.End-o.Start+2)/3, h.MustOrder(dca.GetOrder(o.ID)).ExecutionLogCount()) // one log per 3 rounds, none released
		h.Info(ufmt.Sprintf("GetClaimableAmount order #%d (rounds %d-%d): %d BAR, nothing claimed yet", o.ID, o.Start+1, o.End, dca.GetClaimableAmount(o.ID)))
	}

	println()
}

func restartIdleGroup(cur realm) {
	println("[SCENARIO] 2. A joiner restarts the idle group while ended orders are unclaimed")

	frozen := map[uint64]int64{}
	for _, o := range orders {
		frozen[o.ID] = dca.GetClaimableAmount(o.ID)
	}

	testing.SetRealm(h.User("joiner"))
	joiner := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 4321, 1)
	h.Eq(uint64(5), joiner.Start)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	in6, _ := h.Execute(0, cur, groupID)
	h.Eq(int64(4321), in6)

	for _, o := range orders {
		h.Eq(frozen[o.ID], dca.GetClaimableAmount(o.ID)) // ended orders do not share round 6
	}

	h.Info(ufmt.Sprintf("Round 6 sold only the joiner's %d FOO; the claimable amounts of the %d ended orders did not change", in6, len(orders)))

	orders = append(orders, joiner)

	println()
}

func claimEveryOrderInOnePage(cur realm) {
	println("[SCENARIO] 3. One ClaimGroupOrders page pays every order exactly")

	g := h.ModelGroup(groupID)

	count, cursor := h.ClaimGroup(0, cur, groupID, 0, 50)
	h.Eq(len(orders), count)
	h.Eq(uint64(0), cursor)

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		// One payout: its fee is floor(gross * 75 / 10000).
		h.Eq((o.Paid+o.Fee)*75/h.BPS, o.Fee)
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	// The payouts' execution fees stay pending in escrow next to the dust.
	pending := h.PendingExecutionFee(h.BarPath)
	h.Eq(h.TotalCharged(h.BarPath), pending)
	h.Eq(pending, dca.GetPendingExecutionFeeAmount(h.BarPath))

	dust := g.TotalOut - h.TotalPaid(h.BarPath) - pending
	h.Eq(dust+pending, h.Escrow(h.BarPath))
	h.Ok(dust <= int64(len(orders)), "one final claim leaves at most one unit per order")
	h.Info(ufmt.Sprintf("Minute group total: orders received %d BAR, owners were paid %d BAR, %d BAR execution fee pending, %d BAR dust stays in escrow",
		g.TotalOut, h.TotalPaid(h.BarPath), pending, dust))

	println()
}

func claimHourlyOrdersByThirdParty(cur realm) {
	println("[SCENARIO] 4. Hourly group: four rounds without claims, then one Claim per order by a third party")

	hourOrders := []*h.Order{}

	for i := 0; i < 3; i++ {
		testing.SetRealm(h.User(ufmt.Sprintf("hour%d", i)))
		hourOrders = append(hourOrders, h.Create(0, cur, h.FooPath, h.BarPath, h.Hour, 0, int64(5000+i*1111), int64(2+i)))
	}

	hg := h.ModelGroup(hourID)
	testing.SetRealm(h.KeeperRealm)

	// The first hourly round forwards the minute group's pending BAR fees.
	minutePending := h.PendingExecutionFee(h.BarPath)
	h.Ok(minutePending > 0, "the minute group's payouts left a fee pending")

	for hg.OrderAmount() > 0 {
		h.SkipToNext(hourID)
		h.Execute(0, cur, hourID)

		if hg.Round == 1 {
			h.Eq(minutePending, h.TotalForwarded(h.BarPath))
			h.Eq(int64(0), dca.GetPendingExecutionFeeAmount(h.BarPath))
		}
	}

	h.Eq(uint64(4), hg.Round)

	var anyone runtime.Realm = h.User("anyone")

	paidBefore := h.TotalPaid(h.BarPath)
	chargedBefore := h.TotalCharged(h.BarPath)

	for _, o := range hourOrders {
		testing.SetRealm(anyone)
		h.Claim(0, cur, o) // anyone may claim; the output goes to the owner
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		h.Eq(int64(0), h.BalanceOf(h.BarPath, anyone.Address()))
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq((o.Paid+o.Fee)*75/h.BPS, o.Fee)
	}

	hourPaid := h.TotalPaid(h.BarPath) - paidBefore
	hourFee := h.TotalCharged(h.BarPath) - chargedBefore
	h.Eq(hourFee, h.PendingExecutionFee(h.BarPath))
	h.Ok(hg.TotalOut-hourPaid-hourFee <= int64(len(hourOrders)), "hourly dust bounded")
	h.Info(ufmt.Sprintf("Hourly group total: orders received %d BAR, owners were paid %d BAR, %d BAR execution fee pending", hg.TotalOut, hourPaid, hourFee))

	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 75 bps
//
// [SCENARIO] 1. Eight orders (two join late) run every round, nobody claims
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 800 FOO per round, 2 rounds, execution fee 75 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-2, deposit 1600 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 1600 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1797 FOO per round, 3 rounds, execution fee 75 bps
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 5391 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 6991 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2794 FOO per round, 4 rounds, execution fee 75 bps
//     order   : #3 in FOO>BAR:60:0, rounds 1-4, deposit 11176 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 18167 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3791 FOO per round, 5 rounds, execution fee 75 bps
//     order   : #4 in FOO>BAR:60:0, rounds 1-5, deposit 18955 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 37122 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 4788 FOO per round, 2 rounds, execution fee 75 bps
//     order   : #5 in FOO>BAR:60:0, rounds 1-2, deposit 9576 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 46698 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 5785 FOO per round, 3 rounds, execution fee 75 bps
//     order   : #6 in FOO>BAR:60:0, rounds 1-3, deposit 17355 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 64053 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 19755, amountOutMin 19729
//     round   : 1, sold 19755 FOO, swap out 19729 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 19729 BAR before their execution fees, next round at 1234567980
//     escrow  : 44298 FOO, 19729 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 19755, amountOutMin 19699
//     round   : 2, sold 19755 FOO, swap out 19699 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 19699 BAR before their execution fees, next round at 1234568040
//     escrow  : 24543 FOO, 39428 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user6
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2106 FOO per round, 3 rounds, execution fee 75 bps
//     order   : #7 in FOO>BAR:60:0, rounds 3-5, deposit 6318 FOO, next round at 1234568040
//     logs    : rounds 3-5
//     escrow  : 30861 FOO, 39428 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user7
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2107 FOO per round, 3 rounds, execution fee 75 bps
//     order   : #8 in FOO>BAR:60:0, rounds 3-5, deposit 6321 FOO, next round at 1234568040
//     logs    : rounds 3-5
//     escrow  : 37182 FOO, 39428 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 18380, amountOutMin 18299
//     round   : 3, sold 18380 FOO, swap out 18299 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 18299 BAR before their execution fees, next round at 1234568100
//     escrow  : 18802 FOO, 57727 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 10798, amountOutMin 10738
//     round   : 4, sold 10798 FOO, swap out 10738 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 10738 BAR before their execution fees, next round at 1234568160
//     escrow  : 8004 FOO, 68465 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 8004, amountOutMin 7953
//     round   : 5, sold 8004 FOO, swap out 7953 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 7953 BAR before their execution fees, next round at 1234568220
//     escrow  : 0 FOO, 76418 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetClaimableAmount order #1 (rounds 1-2): 1585 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #2 (rounds 1-3): 5335 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #3 (rounds 1-4): 11053 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #4 (rounds 1-5): 18736 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #5 (rounds 1-2): 9485 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #6 (rounds 1-3): 17176 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #7 (rounds 3-5): 6236 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #8 (rounds 3-5): 6239 BAR, nothing claimed yet
//
// [SCENARIO] 2. A joiner restarts the idle group while ended orders are unclaimed
// [INFO] CreateOrder by joiner
//     input   : FOO -> BAR, interval 60s, slot offset 0, 4321 FOO per round, 1 rounds, execution fee 75 bps
//     order   : #9 in FOO>BAR:60:0, rounds 6, deposit 4321 FOO, next round at 1234568160
//     logs    : rounds 6
//     escrow  : 4321 FOO, 76418 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4321, amountOutMin 4291
//     round   : 6, sold 4321 FOO, swap out 4291 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 4291 BAR before their execution fees, next round at 1234568220
//     escrow  : 0 FOO, 80709 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6 sold only the joiner's 4321 FOO; the claimable amounts of the 8 ended orders did not change
//
// [SCENARIO] 3. One ClaimGroupOrders page pays every order exactly
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 9, claimed 9, next cursor 0
//     order #1: 1585 BAR to user0, 1585 BAR claimed in total, execution fee 11 BAR at 75 bps, completed
//     order #2: 5335 BAR to user1, 5335 BAR claimed in total, execution fee 40 BAR at 75 bps, completed
//     order #3: 11053 BAR to user2, 11053 BAR claimed in total, execution fee 83 BAR at 75 bps, completed
//     order #4: 18736 BAR to user3, 18736 BAR claimed in total, execution fee 141 BAR at 75 bps, completed
//     order #5: 9485 BAR to user4, 9485 BAR claimed in total, execution fee 71 BAR at 75 bps, completed
//     order #6: 17176 BAR to user5, 17176 BAR claimed in total, execution fee 129 BAR at 75 bps, completed
//     order #7: 6236 BAR to user6, 6236 BAR claimed in total, execution fee 47 BAR at 75 bps, completed
//     order #8: 6239 BAR to user7, 6239 BAR claimed in total, execution fee 47 BAR at 75 bps, completed
//     order #9: 4258 BAR to joiner, 4258 BAR claimed in total, execution fee 32 BAR at 75 bps, completed
//     escrow  : 0 FOO, 606 BAR, pending execution fee 0 FOO / 601 BAR
// [INFO] Minute group total: orders received 80709 BAR, owners were paid 80103 BAR, 601 BAR execution fee pending, 5 BAR dust stays in escrow
//
// [SCENARIO] 4. Hourly group: four rounds without claims, then one Claim per order by a third party
// [INFO] CreateOrder by hour0
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 5000 FOO per round, 2 rounds, execution fee 75 bps
//     order   : #10 in FOO>BAR:3600:0, rounds 1-2, deposit 10000 FOO, next round at 1234569600
//     logs    : rounds 1-2
//     escrow  : 10000 FOO, 606 BAR, pending execution fee 0 FOO / 601 BAR
// [INFO] CreateOrder by hour1
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 6111 FOO per round, 3 rounds, execution fee 75 bps
//     order   : #11 in FOO>BAR:3600:0, rounds 1-3, deposit 18333 FOO, next round at 1234569600
//     logs    : rounds 1-3
//     escrow  : 28333 FOO, 606 BAR, pending execution fee 0 FOO / 601 BAR
// [INFO] CreateOrder by hour2
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 7222 FOO per round, 4 rounds, execution fee 75 bps
//     order   : #12 in FOO>BAR:3600:0, rounds 1-4, deposit 28888 FOO, next round at 1234569600
//     logs    : rounds 1-3, 4
//     escrow  : 57221 FOO, 606 BAR, pending execution fee 0 FOO / 601 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 18333, amountOutMin 18193
//     round   : 1, sold 18333 FOO, swap out 18193 BAR, max order fee rate 75 bps, pending execution fee forwarded 601 BAR
//     orders  : receive 18193 BAR before their execution fees, next round at 1234573200
//     escrow  : 38888 FOO, 18198 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 18333, amountOutMin 18167
//     round   : 2, sold 18333 FOO, swap out 18167 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 18167 BAR before their execution fees, next round at 1234576800
//     escrow  : 20555 FOO, 36365 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 13333, amountOutMin 13196
//     round   : 3, sold 13333 FOO, swap out 13196 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 13196 BAR before their execution fees, next round at 1234580400
//     escrow  : 7222 FOO, 49561 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 7222, amountOutMin 7142
//     round   : 4, sold 7222 FOO, swap out 7142 BAR, max order fee rate 75 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 7142 BAR before their execution fees, next round at 1234584000
//     escrow  : 0 FOO, 56703 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #10 by anyone
//     paid    : 9842 BAR to hour0, 9842 BAR claimed in total, execution fee 74 BAR at 75 bps, completed
//     escrow  : 0 FOO, 46861 BAR, pending execution fee 0 FOO / 74 BAR
// [INFO] Claim order #11 by anyone
//     paid    : 18032 BAR to hour1, 18032 BAR claimed in total, execution fee 136 BAR at 75 bps, completed
//     escrow  : 0 FOO, 28829 BAR, pending execution fee 0 FOO / 210 BAR
// [INFO] Claim order #12 by anyone
//     paid    : 28399 BAR to hour2, 28399 BAR claimed in total, execution fee 214 BAR at 75 bps, completed
//     escrow  : 0 FOO, 430 BAR, pending execution fee 0 FOO / 424 BAR
// [INFO] Hourly group total: orders received 56698 BAR, owners were paid 56273 BAR, 424 BAR execution fee pending
//
// [SCENARIO] done
