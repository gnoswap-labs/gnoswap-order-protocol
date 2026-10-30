// PKGPATH: gno.land/r/demo/main

// DCA order - rounds run without any claim; afterwards a single
// ClaimGroupOrders pass (and, for an hourly group, one Claim per order by a
// third party) pays everything accrued exactly, completes and deletes every
// order, and releases every execution log. An order joining the idle group
// while ended orders are still unclaimed does not share their rounds.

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
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Ok(dust <= int64(len(orders)), "one final claim leaves at most one unit per order")
	h.Info(ufmt.Sprintf("Minute group total: orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow", g.TotalOut, h.TotalPaid(h.BarPath), dust))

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

	for hg.OrderAmount() > 0 {
		h.SkipToNext(hourID)
		h.Execute(0, cur, hourID)
	}

	h.Eq(uint64(4), hg.Round)

	var anyone runtime.Realm = h.User("anyone")

	paidBefore := h.TotalPaid(h.BarPath)

	for _, o := range hourOrders {
		testing.SetRealm(anyone)
		h.Claim(0, cur, o) // anyone may claim; the output goes to the owner
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		h.Eq(int64(0), h.BalanceOf(h.BarPath, anyone.Address()))
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
	}

	h.Ok(hg.TotalOut-(h.TotalPaid(h.BarPath)-paidBefore) <= int64(len(hourOrders)), "hourly dust bounded")
	h.Info(ufmt.Sprintf("Hourly group total: orders received %d BAR, owners were paid %d BAR", hg.TotalOut, h.TotalPaid(h.BarPath)-paidBefore))

	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] SetExecutionFeeRate 75 bps
//
// [SCENARIO] 1. Eight orders (two join late) run every round, nobody claims
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 800 FOO per round, 2 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-2, deposit 1600 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 1600 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1797 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-3, deposit 5391 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 6991 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2794 FOO per round, 4 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 1-4, deposit 11176 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4
//     escrow  : 18167 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user3
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3791 FOO per round, 5 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 1-5, deposit 18955 FOO, next round at 1234567920
//     logs    : rounds 1-3, 4-5
//     escrow  : 37122 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user4
//     input   : FOO -> BAR, interval 60s, slot offset 0, 4788 FOO per round, 2 rounds
//     order   : #5 in FOO>BAR:60:0, rounds 1-2, deposit 9576 FOO, next round at 1234567920
//     logs    : rounds 1-2
//     escrow  : 46698 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user5
//     input   : FOO -> BAR, interval 60s, slot offset 0, 5785 FOO per round, 3 rounds
//     order   : #6 in FOO>BAR:60:0, rounds 1-3, deposit 17355 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 64053 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 19755, amountOutMin 19700
//     round   : 1, sold 19755 FOO, swap out 19700 BAR, router fee 29 BAR, execution fee 147 BAR
//     orders  : receive 19553 BAR, next round at 1234567980
//     escrow  : 44298 FOO, 19553 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 19755, amountOutMin 19670
//     round   : 2, sold 19755 FOO, swap out 19670 BAR, router fee 29 BAR, execution fee 147 BAR
//     orders  : receive 19523 BAR, next round at 1234568040
//     escrow  : 24543 FOO, 39076 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user6
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2106 FOO per round, 3 rounds
//     order   : #7 in FOO>BAR:60:0, rounds 3-5, deposit 6318 FOO, next round at 1234568040
//     logs    : rounds 3-5
//     escrow  : 30861 FOO, 39076 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user7
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2107 FOO per round, 3 rounds
//     order   : #8 in FOO>BAR:60:0, rounds 3-5, deposit 6321 FOO, next round at 1234568040
//     logs    : rounds 3-5
//     escrow  : 37182 FOO, 39076 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 18380, amountOutMin 18272
//     round   : 3, sold 18380 FOO, swap out 18272 BAR, router fee 27 BAR, execution fee 137 BAR
//     orders  : receive 18135 BAR, next round at 1234568100
//     escrow  : 18802 FOO, 57211 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 10798, amountOutMin 10722
//     round   : 4, sold 10798 FOO, swap out 10722 BAR, router fee 16 BAR, execution fee 80 BAR
//     orders  : receive 10642 BAR, next round at 1234568160
//     escrow  : 8004 FOO, 67853 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 8004, amountOutMin 7942
//     round   : 5, sold 8004 FOO, swap out 7942 BAR, router fee 11 BAR, execution fee 59 BAR
//     orders  : receive 7883 BAR, next round at 1234568220
//     escrow  : 0 FOO, 75736 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetClaimableAmount order #1 (rounds 1-2): 1582 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #2 (rounds 1-3): 5327 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #3 (rounds 1-4): 11037 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #4 (rounds 1-5): 18709 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #5 (rounds 1-2): 9470 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #6 (rounds 1-3): 17150 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #7 (rounds 3-5): 6227 BAR, nothing claimed yet
// [INFO] GetClaimableAmount order #8 (rounds 3-5): 6230 BAR, nothing claimed yet
//
// [SCENARIO] 2. A joiner restarts the idle group while ended orders are unclaimed
// [INFO] CreateOrder by joiner
//     input   : FOO -> BAR, interval 60s, slot offset 0, 4321 FOO per round, 1 rounds
//     order   : #9 in FOO>BAR:60:0, rounds 6, deposit 4321 FOO, next round at 1234568160
//     logs    : rounds 6
//     escrow  : 4321 FOO, 75736 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4321, amountOutMin 4285
//     round   : 6, sold 4321 FOO, swap out 4285 BAR, router fee 6 BAR, execution fee 32 BAR
//     orders  : receive 4253 BAR, next round at 1234568220
//     escrow  : 0 FOO, 79989 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6 sold only the joiner's 4321 FOO; the claimable amounts of the 8 ended orders did not change
//
// [SCENARIO] 3. One ClaimGroupOrders page pays every order exactly
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 50
//     result  : examined 9, claimed 9, next cursor 0
//     order #1: 1582 BAR to user0, 1582 BAR claimed in total, completed
//     order #2: 5327 BAR to user1, 5327 BAR claimed in total, completed
//     order #3: 11037 BAR to user2, 11037 BAR claimed in total, completed
//     order #4: 18709 BAR to user3, 18709 BAR claimed in total, completed
//     order #5: 9470 BAR to user4, 9470 BAR claimed in total, completed
//     order #6: 17150 BAR to user5, 17150 BAR claimed in total, completed
//     order #7: 6227 BAR to user6, 6227 BAR claimed in total, completed
//     order #8: 6230 BAR to user7, 6230 BAR claimed in total, completed
//     order #9: 4252 BAR to joiner, 4252 BAR claimed in total, completed
//     escrow  : 0 FOO, 5 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Minute group total: orders received 79989 BAR, owners were paid 79984 BAR, 5 BAR dust stays in escrow
//
// [SCENARIO] 4. Hourly group: four rounds without claims, then one Claim per order by a third party
// [INFO] CreateOrder by hour0
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 5000 FOO per round, 2 rounds
//     order   : #10 in FOO>BAR:3600:0, rounds 1-2, deposit 10000 FOO, next round at 1234569600
//     logs    : rounds 1-2
//     escrow  : 10000 FOO, 5 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by hour1
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 6111 FOO per round, 3 rounds
//     order   : #11 in FOO>BAR:3600:0, rounds 1-3, deposit 18333 FOO, next round at 1234569600
//     logs    : rounds 1-3
//     escrow  : 28333 FOO, 5 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by hour2
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 7222 FOO per round, 4 rounds
//     order   : #12 in FOO>BAR:3600:0, rounds 1-4, deposit 28888 FOO, next round at 1234569600
//     logs    : rounds 1-3, 4
//     escrow  : 57221 FOO, 5 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 18333, amountOutMin 18166
//     round   : 1, sold 18333 FOO, swap out 18166 BAR, router fee 27 BAR, execution fee 136 BAR
//     orders  : receive 18030 BAR, next round at 1234573200
//     escrow  : 38888 FOO, 18035 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 18333, amountOutMin 18140
//     round   : 2, sold 18333 FOO, swap out 18140 BAR, router fee 27 BAR, execution fee 136 BAR
//     orders  : receive 18004 BAR, next round at 1234576800
//     escrow  : 20555 FOO, 36039 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 13333, amountOutMin 13177
//     round   : 3, sold 13333 FOO, swap out 13177 BAR, router fee 19 BAR, execution fee 98 BAR
//     orders  : receive 13079 BAR, next round at 1234580400
//     escrow  : 7222 FOO, 49118 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 7222, amountOutMin 7132
//     round   : 4, sold 7222 FOO, swap out 7132 BAR, router fee 10 BAR, execution fee 53 BAR
//     orders  : receive 7079 BAR, next round at 1234584000
//     escrow  : 0 FOO, 56197 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #10 by anyone
//     paid    : 9827 BAR to hour0, 9827 BAR claimed in total, completed
//     escrow  : 0 FOO, 46370 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #11 by anyone
//     paid    : 18005 BAR to hour1, 18005 BAR claimed in total, completed
//     escrow  : 0 FOO, 28365 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Claim order #12 by anyone
//     paid    : 28358 BAR to hour2, 28358 BAR claimed in total, completed
//     escrow  : 0 FOO, 7 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Hourly group total: orders received 56192 BAR, owners were paid 56190 BAR
//
// [SCENARIO] done
