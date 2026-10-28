// PKGPATH: gno.land/r/demo/main

// DCA order - several groups of one pair run in parallel: FOO -> BAR and
// BAR -> FOO (reverse direction) at 60s, FOO -> BAR at 120s, and BAR -> FOO
// at 180s. Rounds interleave on one pool and move its price both ways; each
// group keeps its own round, schedule, accumulator, and orders, and the
// escrow of each token always equals what the model owes in that token
// (input of unexecuted rounds of the groups selling it, plus output credited
// and unpaid to the groups buying it). The executor earns its fee in each
// round's output token.

package main

import (
	"chain/runtime"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	fooBar60  = h.FooBar(h.Minute)
	barFoo60  = h.BarFoo(h.Minute)
	fooBar120 = h.FooBar(120)
	barFoo180 = h.BarFoo(180)
	owners    = map[uint64]runtime.Realm{}
)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 30)
	h.SetProtocolFeeRate(0, cur, 100)
	dca.AddAllowedInterval(cross(cur), 120)
	dca.AddAllowedInterval(cross(cur), 180)

	println("[SCENARIO] 1. Orders in four groups, both directions")
	create(cur, "alice", h.FooPath, h.BarPath, h.Minute, 1000, 4)
	create(cur, "bob", h.FooPath, h.BarPath, h.Minute, 2500, 2)
	create(cur, "carol", h.BarPath, h.FooPath, h.Minute, 1500, 5)
	create(cur, "dave", h.BarPath, h.FooPath, h.Minute, 700, 3)
	create(cur, "erin", h.FooPath, h.BarPath, 120, 4000, 3)
	create(cur, "frank", h.BarPath, h.FooPath, 180, 3000, 2)
	h.Eq(barFoo180+","+barFoo60+","+fooBar120+","+fooBar60, h.GroupIDs(10))

	// The same address may hold orders in both directions.
	create(cur, "alice", h.BarPath, h.FooPath, h.Minute, 800, 2)

	println("[SCENARIO] 2. Rounds interleave until every group is idle; each group's input is its own")

	groups := []*h.Group{h.ModelGroup(fooBar60), h.ModelGroup(barFoo60), h.ModelGroup(fooBar120), h.ModelGroup(barFoo180)}
	testing.SetRealm(h.KeeperRealm)

	for step := 0; ; step++ {
		next := int64(0)

		for _, g := range groups {
			if g.OrderAmount() > 0 && (next == 0 || g.Next < next) {
				next = g.Next
			}
		}

		if next == 0 {
			break
		}

		h.SkipTo(next)

		for _, g := range groups {
			if g.OrderAmount() == 0 || g.Next != next {
				continue
			}

			want := g.OrderAmount()
			in, out := h.Execute(0, cur, g.ID)
			h.Eq(want, in)
			println("[INFO] t", next, g.InputToken[len("gno.land/r/onbloc/"):], "->", g.OutputToken[len("gno.land/r/onbloc/"):],
				g.Interval, "round", g.Round, "in", in, "out", out)
		}

		// Mid-run, a reverse-direction order is claimed while others run.
		if step == 2 {
			o := h.OrderOf(3)
			testing.SetRealm(owners[o.ID])
			h.Claim(0, cur, o)
			testing.SetRealm(h.KeeperRealm)
		}
	}

	h.Eq(uint64(4), h.ModelGroup(fooBar60).Round)
	h.Eq(uint64(5), h.ModelGroup(barFoo60).Round)
	h.Eq(uint64(3), h.ModelGroup(fooBar120).Round)
	h.Eq(uint64(2), h.ModelGroup(barFoo180).Round)

	println("[SCENARIO] 3. Keeper pages per group pay each group's owners in its output token")

	for _, g := range groups {
		h.ClaimGroupAll(0, cur, g.ID, 0, 50)
		println("[INFO] group", g.ID, "out", g.TotalOut)
	}

	for _, o := range h.Orders() {
		h.Ok(!h.OrderExists(o.ID), "settled")
	}

	println("[SCENARIO] 4. Escrow: only rounding dust in both tokens; the keeper earned fees in both")
	h.Ok(h.BalanceOf(h.FooPath, h.KeeperAddr) > 0, "fees from BAR -> FOO rounds are paid in FOO")
	h.Ok(h.BalanceOf(h.BarPath, h.KeeperAddr) > 0, "fees from FOO -> BAR rounds are paid in BAR")
	h.Ok(h.Escrow(h.FooPath) <= 8 && h.Escrow(h.BarPath) <= 8, "dust bounded")
	println("[INFO] dust FOO", h.Escrow(h.FooPath), "BAR", h.Escrow(h.BarPath),
		"keeper fees FOO", h.BalanceOf(h.FooPath, h.KeeperAddr), "BAR", h.BalanceOf(h.BarPath, h.KeeperAddr))

	println("[SCENARIO] done")
}

func create(cur realm, name string, in string, out string, interval int64, ape int64, count int64) {
	user := h.User(name)
	testing.SetRealm(user)

	o := h.Create(0, cur, in, out, interval, 0, ape, count)
	owners[o.ID] = user
	println(ufmt.Sprintf("[INFO] order %d %s %d x %d in %s", o.ID, name, ape, count, o.GroupID))
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=30
// [INFO] config protocolFeeRate=100
// [SCENARIO] 1. Orders in four groups, both directions
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-4 deposit=4000 next=1234567920
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=4000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 1 alice 1000 x 4 in gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=2500 rounds=1-2 deposit=5000 next=1234567920
// [INFO] log order=2 logs=[1-2]
// [INFO] escrow FOO=9000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 2 bob 2500 x 2 in gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0
// [INFO] create order=3 owner=carol group=BAR>FOO:60:0 amountPerExecution=1500 rounds=1-5 deposit=7500 next=1234567920
// [INFO] log order=3 logs=[1-3 4-5]
// [INFO] escrow FOO=9000 BAR=7500 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 3 carol 1500 x 5 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0
// [INFO] create order=4 owner=dave group=BAR>FOO:60:0 amountPerExecution=700 rounds=1-3 deposit=2100 next=1234567920
// [INFO] log order=4 logs=[1-3]
// [INFO] escrow FOO=9000 BAR=9600 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 4 dave 700 x 3 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0
// [INFO] create order=5 owner=erin group=FOO>BAR:120:0 amountPerExecution=4000 rounds=1-3 deposit=12000 next=1234567920
// [INFO] log order=5 logs=[1-3]
// [INFO] escrow FOO=21000 BAR=9600 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 5 erin 4000 x 3 in gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:120:0
// [INFO] create order=6 owner=frank group=BAR>FOO:180:0 amountPerExecution=3000 rounds=1-2 deposit=6000 next=1234567980
// [INFO] log order=6 logs=[1-2]
// [INFO] escrow FOO=21000 BAR=15600 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 6 frank 3000 x 2 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:180:0
// [INFO] create order=7 owner=alice group=BAR>FOO:60:0 amountPerExecution=800 rounds=1-2 deposit=1600 next=1234567920
// [INFO] log order=7 logs=[1-2]
// [INFO] escrow FOO=21000 BAR=17200 pendingProtocolFee=FOO:0,BAR:0
// [INFO] order 7 alice 800 x 2 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0
// [SCENARIO] 2. Rounds interleave until every group is idle; each group's input is its own
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=3500 swapOut=3492 routerFee=5 executionFee=10 protocolFee=34 orderOut=3448 next=1234567980
// [INFO] escrow FOO=17500 BAR=20648 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567920 foo.FOO -> bar.BAR 60 round 1 in 3500 out 3448
// [INFO] round group=BAR>FOO:60:0 round=1 executor=keeper amountIn=3000 swapOut=2994 routerFee=4 executionFee=8 protocolFee=29 orderOut=2957 next=1234567980
// [INFO] escrow FOO=20457 BAR=17648 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567920 bar.BAR -> foo.FOO 60 round 1 in 3000 out 2957
// [INFO] round group=FOO>BAR:120:0 round=1 executor=keeper amountIn=4000 swapOut=3992 routerFee=5 executionFee=11 protocolFee=39 orderOut=3942 next=1234568040
// [INFO] escrow FOO=16457 BAR=21590 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567920 foo.FOO -> bar.BAR 120 round 1 in 4000 out 3942
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=3500 swapOut=3491 routerFee=5 executionFee=10 protocolFee=34 orderOut=3447 next=1234568040
// [INFO] escrow FOO=12957 BAR=25037 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567980 foo.FOO -> bar.BAR 60 round 2 in 3500 out 3447
// [INFO] round group=BAR>FOO:60:0 round=2 executor=keeper amountIn=3000 swapOut=2995 routerFee=4 executionFee=8 protocolFee=29 orderOut=2958 next=1234568040
// [INFO] escrow FOO=15915 BAR=22037 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567980 bar.BAR -> foo.FOO 60 round 2 in 3000 out 2958
// [INFO] round group=BAR>FOO:180:0 round=1 executor=keeper amountIn=3000 swapOut=2994 routerFee=4 executionFee=8 protocolFee=29 orderOut=2957 next=1234568160
// [INFO] escrow FOO=18872 BAR=19037 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234567980 bar.BAR -> foo.FOO 180 round 1 in 3000 out 2957
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234568100
// [INFO] escrow FOO=17872 BAR=20023 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568040 foo.FOO -> bar.BAR 60 round 3 in 1000 out 986
// [INFO] round group=BAR>FOO:60:0 round=3 executor=keeper amountIn=2200 swapOut=2195 routerFee=3 executionFee=6 protocolFee=21 orderOut=2168 next=1234568100
// [INFO] escrow FOO=20040 BAR=17823 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568040 bar.BAR -> foo.FOO 60 round 3 in 2200 out 2168
// [INFO] round group=FOO>BAR:120:0 round=2 executor=keeper amountIn=4000 swapOut=3992 routerFee=5 executionFee=11 protocolFee=39 orderOut=3942 next=1234568160
// [INFO] escrow FOO=16040 BAR=21765 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568040 foo.FOO -> bar.BAR 120 round 2 in 4000 out 3942
// [INFO] claim order=3 owner=carol paid=4435 claimedAmount=4435 debtX128=1006256205332720604759800335340275785300 status=active
// [INFO] log order=3 logs=[4-5]
// [INFO] escrow FOO=11605 BAR=21765 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=2 protocolFee=9 orderOut=986 next=1234568160
// [INFO] escrow FOO=10605 BAR=22751 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568100 foo.FOO -> bar.BAR 60 round 4 in 1000 out 986
// [INFO] round group=BAR>FOO:60:0 round=4 executor=keeper amountIn=1500 swapOut=1497 routerFee=2 executionFee=4 protocolFee=14 orderOut=1479 next=1234568160
// [INFO] escrow FOO=12084 BAR=21251 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568100 bar.BAR -> foo.FOO 60 round 4 in 1500 out 1479
// [INFO] round group=BAR>FOO:60:0 round=5 executor=keeper amountIn=1500 swapOut=1497 routerFee=2 executionFee=4 protocolFee=14 orderOut=1479 next=1234568220
// [INFO] escrow FOO=13563 BAR=19751 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568160 bar.BAR -> foo.FOO 60 round 5 in 1500 out 1479
// [INFO] round group=FOO>BAR:120:0 round=3 executor=keeper amountIn=4000 swapOut=3991 routerFee=5 executionFee=11 protocolFee=39 orderOut=3941 next=1234568280
// [INFO] escrow FOO=9563 BAR=23692 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568160 foo.FOO -> bar.BAR 120 round 3 in 4000 out 3941
// [INFO] round group=BAR>FOO:180:0 round=2 executor=keeper amountIn=3000 swapOut=2995 routerFee=4 executionFee=8 protocolFee=29 orderOut=2958 next=1234568340
// [INFO] escrow FOO=12521 BAR=20692 pendingProtocolFee=FOO:0,BAR:0
// [INFO] t 1234568160 bar.BAR -> foo.FOO 180 round 2 in 3000 out 2958
// [SCENARIO] 3. Keeper pages per group pay each group's owners in its output token
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=2 claimed=2 next=0
// [INFO] pay order=1 owner=alice paid=3941 claimedAmount=3941 debtX128=1341393090402339422972622702496030289557 status=completed
// [INFO] pay order=2 owner=bob paid=4924 claimedAmount=4924 debtX128=670356262834248773022847976640583376567 status=completed
// [INFO] escrow FOO=12521 BAR=11827 pendingProtocolFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0 out 8867
// [INFO] page group=BAR>FOO:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=3 owner=carol paid=2957 claimedAmount=7392 debtX128=1677293032900811254709575061195722698290 status=completed
// [INFO] pay order=4 owner=dave paid=2069 claimedAmount=2069 debtX128=1006256205332720604759800335340275785300 status=completed
// [INFO] pay order=7 owner=alice paid=1577 claimedAmount=1577 debtX128=670923400112450337128620267652969656920 status=completed
// [INFO] escrow FOO=5918 BAR=11827 pendingProtocolFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0 out 11041
// [INFO] page group=FOO>BAR:120:0 after=0 max=50 examined=1 claimed=1 next=0
// [INFO] pay order=5 owner=erin paid=11824 claimedAmount=11824 debtX128=1005959747210024332613601183220164775115 status=completed
// [INFO] escrow FOO=5918 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:120:0 out 11825
// [INFO] page group=BAR>FOO:180:0 after=0 max=50 examined=1 claimed=1 next=0
// [INFO] pay order=6 owner=frank paid=5914 claimedAmount=5914 debtX128=670923400112450337128620267652969656920 status=completed
// [INFO] escrow FOO=4 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:180:0 out 5915
// [SCENARIO] 4. Escrow: only rounding dust in both tokens; the keeper earned fees in both
// [INFO] dust FOO 4 BAR 3 keeper fees FOO 46 BAR 57
// [SCENARIO] done
