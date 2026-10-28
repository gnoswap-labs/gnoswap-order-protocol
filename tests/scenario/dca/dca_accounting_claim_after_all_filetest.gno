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

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 40)
	h.SetProtocolFeeRate(0, cur, 75)

	println("[SCENARIO] 1. Eight orders (two join late) run every round, nobody claims")

	orders := []*h.Order{}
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
		println("[INFO] order", o.ID, "rounds", o.Start+1, "-", o.End, "claimable", dca.GetClaimableAmount(o.ID))
	}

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

	orders = append(orders, joiner)

	println("[SCENARIO] 3. One ClaimGroupOrders page pays every order exactly")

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
	println("[INFO] group 60 out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust)

	println("[SCENARIO] 4. Hourly group: four rounds without claims, then one Claim per order by a third party")

	hourID := h.FooBar(h.Hour)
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
	println("[INFO] group 3600 out", hg.TotalOut, "paid", h.TotalPaid(h.BarPath)-paidBefore)

	println("[SCENARIO] done")
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=40
// [INFO] config protocolFeeRate=75
// [SCENARIO] 1. Eight orders (two join late) run every round, nobody claims
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=800 rounds=1-2 deposit=1600 next=1234567920
// [INFO] log order=1 logs=[1-2]
// [INFO] escrow FOO=1600 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=1797 rounds=1-3 deposit=5391 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=6991 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=2794 rounds=1-4 deposit=11176 next=1234567920
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=18167 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=3791 rounds=1-5 deposit=18955 next=1234567920
// [INFO] log order=4 logs=[1-3 4-5]
// [INFO] escrow FOO=37122 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=5 owner=user4 group=FOO>BAR:60:0 amountPerExecution=4788 rounds=1-2 deposit=9576 next=1234567920
// [INFO] log order=5 logs=[1-2]
// [INFO] escrow FOO=46698 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=6 owner=user5 group=FOO>BAR:60:0 amountPerExecution=5785 rounds=1-3 deposit=17355 next=1234567920
// [INFO] log order=6 logs=[1-3]
// [INFO] escrow FOO=64053 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=19755 swapOut=19700 routerFee=29 executionFee=78 protocolFee=147 orderOut=19475 next=1234567980
// [INFO] escrow FOO=44298 BAR=19475 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=19755 swapOut=19670 routerFee=29 executionFee=78 protocolFee=147 orderOut=19445 next=1234568040
// [INFO] escrow FOO=24543 BAR=38920 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=7 owner=user6 group=FOO>BAR:60:0 amountPerExecution=2106 rounds=3-5 deposit=6318 next=1234568040
// [INFO] log order=7 logs=[3-5]
// [INFO] escrow FOO=30861 BAR=38920 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=8 owner=user7 group=FOO>BAR:60:0 amountPerExecution=2107 rounds=3-5 deposit=6321 next=1234568040
// [INFO] log order=8 logs=[3-5]
// [INFO] escrow FOO=37182 BAR=38920 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=18380 swapOut=18272 routerFee=27 executionFee=73 protocolFee=137 orderOut=18062 next=1234568100
// [INFO] escrow FOO=18802 BAR=56982 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=10798 swapOut=10722 routerFee=16 executionFee=42 protocolFee=80 orderOut=10600 next=1234568160
// [INFO] escrow FOO=8004 BAR=67582 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=8004 swapOut=7942 routerFee=11 executionFee=31 protocolFee=59 orderOut=7852 next=1234568220
// [INFO] escrow FOO=0 BAR=75434 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 rounds 1 - 2 claimable 1576
// [INFO] order 2 rounds 1 - 3 claimable 5306
// [INFO] order 3 rounds 1 - 4 claimable 10992
// [INFO] order 4 rounds 1 - 5 claimable 18634
// [INFO] order 5 rounds 1 - 2 claimable 9433
// [INFO] order 6 rounds 1 - 3 claimable 17082
// [INFO] order 7 rounds 3 - 5 claimable 6202
// [INFO] order 8 rounds 3 - 5 claimable 6205
// [SCENARIO] 2. A joiner restarts the idle group while ended orders are unclaimed
// [INFO] create order=9 owner=joiner group=FOO>BAR:60:0 amountPerExecution=4321 rounds=6-6 deposit=4321 next=1234568160
// [INFO] log order=9 logs=[6]
// [INFO] escrow FOO=4321 BAR=75434 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=6 executor=keeper amountIn=4321 swapOut=4285 routerFee=6 executionFee=17 protocolFee=32 orderOut=4236 next=1234568220
// [INFO] escrow FOO=0 BAR=79670 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 3. One ClaimGroupOrders page pays every order exactly
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=9 claimed=9 next=0
// [INFO] pay order=1 owner=user0 paid=1576 claimedAmount=1576 debtX128=670401909418523158592484926410752659572 status=completed
// [INFO] pay order=2 owner=user1 paid=5306 claimedAmount=5306 debtX128=1004796910034735918498658602114376023843 status=completed
// [INFO] pay order=3 owner=user2 paid=10992 claimedAmount=10992 debtX128=1338839611401836095634403262123335372003 status=completed
// [INFO] pay order=4 owner=user3 paid=18634 claimedAmount=18634 debtX128=1672659844418229001070987147374990044210 status=completed
// [INFO] pay order=5 owner=user4 paid=9433 claimedAmount=9433 debtX128=670401909418523158592484926410752659572 status=completed
// [INFO] pay order=6 owner=user5 paid=17082 claimedAmount=17082 debtX128=1004796910034735918498658602114376023843 status=completed
// [INFO] pay order=7 owner=user6 paid=6202 claimedAmount=6202 debtX128=1672659844418229001070987147374990044210 status=completed
// [INFO] pay order=8 owner=user7 paid=6205 claimedAmount=6205 debtX128=1672659844418229001070987147374990044210 status=completed
// [INFO] pay order=9 owner=joiner paid=4235 claimedAmount=4235 debtX128=2006248390189368860184816084445337219337 status=completed
// [INFO] escrow FOO=0 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] group 60 out 79670 paid 79665 dust 5
// [SCENARIO] 4. Hourly group: four rounds without claims, then one Claim per order by a third party
// [INFO] create order=10 owner=hour0 group=FOO>BAR:3600:0 amountPerExecution=5000 rounds=1-2 deposit=10000 next=1234569600
// [INFO] log order=10 logs=[1-2]
// [INFO] escrow FOO=10000 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=11 owner=hour1 group=FOO>BAR:3600:0 amountPerExecution=6111 rounds=1-3 deposit=18333 next=1234569600
// [INFO] log order=11 logs=[1-3]
// [INFO] escrow FOO=28333 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=12 owner=hour2 group=FOO>BAR:3600:0 amountPerExecution=7222 rounds=1-4 deposit=28888 next=1234569600
// [INFO] log order=12 logs=[1-3 4]
// [INFO] escrow FOO=57221 BAR=5 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:3600:0 round=1 executor=keeper amountIn=18333 swapOut=18166 routerFee=27 executionFee=72 protocolFee=136 orderOut=17958 next=1234573200
// [INFO] escrow FOO=38888 BAR=17963 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:3600:0 round=2 executor=keeper amountIn=18333 swapOut=18140 routerFee=27 executionFee=72 protocolFee=136 orderOut=17932 next=1234576800
// [INFO] escrow FOO=20555 BAR=35895 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:3600:0 round=3 executor=keeper amountIn=13333 swapOut=13177 routerFee=19 executionFee=52 protocolFee=98 orderOut=13027 next=1234580400
// [INFO] escrow FOO=7222 BAR=48922 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:3600:0 round=4 executor=keeper amountIn=7222 swapOut=7132 routerFee=10 executionFee=28 protocolFee=53 orderOut=7051 next=1234584000
// [INFO] escrow FOO=0 BAR=55973 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=10 owner=hour0 paid=9788 claimedAmount=9788 debtX128=666161247411361013129357697088646763166 status=completed
// [INFO] escrow FOO=0 BAR=46185 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=11 owner=hour1 paid=17934 claimedAmount=17934 debtX128=998633938769574870741101566511405668936 status=completed
// [INFO] escrow FOO=0 BAR=28251 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=12 owner=hour2 paid=28245 claimedAmount=28245 debtX128=1330859218354113378894003028295038687348 status=completed
// [INFO] escrow FOO=0 BAR=6 pendingProtocolFee=FOO:0,BAR:0
// [INFO] group 3600 out 55968 paid 55967
// [SCENARIO] done
