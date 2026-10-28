// PKGPATH: gno.land/r/demo/main

// DCA order - several groups of one pair run in parallel: FOO -> BAR and
// BAR -> FOO (reverse direction) at 60s, FOO -> BAR at 120s, and BAR -> FOO
// at 180s. Rounds interleave on one pool and move its price both ways; each
// group keeps its own round, schedule, accumulator, and orders, and the
// escrow of each token always equals what the model owes in that token
// (input of unexecuted rounds of the groups selling it, plus output credited
// and unpaid to the groups buying it). Each round's execution fee goes to
// protocol_fee in that round's output token; the keeper earns no tokens.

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
	h.SetExecutionFeeRate(0, cur, 100)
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

	println("[SCENARIO] 4. Escrow: only rounding dust in both tokens; fees went to protocol_fee in both")
	h.Ok(h.BalanceOf(h.FooPath, h.ProtocolFeeAddr) > 0, "fees of BAR -> FOO rounds are in FOO")
	h.Ok(h.BalanceOf(h.BarPath, h.ProtocolFeeAddr) > 0, "fees of FOO -> BAR rounds are in BAR")
	h.Eq(int64(0), h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	h.Ok(h.Escrow(h.FooPath) <= 8 && h.Escrow(h.BarPath) <= 8, "dust bounded")
	println("[INFO] dust FOO", h.Escrow(h.FooPath), "BAR", h.Escrow(h.BarPath),
		"protocol_fee FOO", h.BalanceOf(h.FooPath, h.ProtocolFeeAddr), "BAR", h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))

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
// [INFO] config executionFeeRate=100
// [SCENARIO] 1. Orders in four groups, both directions
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-4 deposit=4000 next=1234567920
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=4000 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 1 alice 1000 x 4 in gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=2500 rounds=1-2 deposit=5000 next=1234567920
// [INFO] log order=2 logs=[1-2]
// [INFO] escrow FOO=9000 BAR=0 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 2 bob 2500 x 2 in gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0
// [INFO] create order=3 owner=carol group=BAR>FOO:60:0 amountPerExecution=1500 rounds=1-5 deposit=7500 next=1234567920
// [INFO] log order=3 logs=[1-3 4-5]
// [INFO] escrow FOO=9000 BAR=7500 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 3 carol 1500 x 5 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0
// [INFO] create order=4 owner=dave group=BAR>FOO:60:0 amountPerExecution=700 rounds=1-3 deposit=2100 next=1234567920
// [INFO] log order=4 logs=[1-3]
// [INFO] escrow FOO=9000 BAR=9600 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 4 dave 700 x 3 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0
// [INFO] create order=5 owner=erin group=FOO>BAR:120:0 amountPerExecution=4000 rounds=1-3 deposit=12000 next=1234567920
// [INFO] log order=5 logs=[1-3]
// [INFO] escrow FOO=21000 BAR=9600 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 5 erin 4000 x 3 in gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:120:0
// [INFO] create order=6 owner=frank group=BAR>FOO:180:0 amountPerExecution=3000 rounds=1-2 deposit=6000 next=1234567980
// [INFO] log order=6 logs=[1-2]
// [INFO] escrow FOO=21000 BAR=15600 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 6 frank 3000 x 2 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:180:0
// [INFO] create order=7 owner=alice group=BAR>FOO:60:0 amountPerExecution=800 rounds=1-2 deposit=1600 next=1234567920
// [INFO] log order=7 logs=[1-2]
// [INFO] escrow FOO=21000 BAR=17200 pendingExecutionFee=FOO:0,BAR:0
// [INFO] order 7 alice 800 x 2 in gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0
// [SCENARIO] 2. Rounds interleave until every group is idle; each group's input is its own
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=3500 swapOut=3492 routerFee=5 executionFee=34 orderOut=3458 next=1234567980
// [INFO] escrow FOO=17500 BAR=20658 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234567920 foo.FOO -> bar.BAR 60 round 1 in 3500 out 3458
// [INFO] round group=BAR>FOO:60:0 round=1 executor=keeper amountIn=3000 swapOut=2994 routerFee=4 executionFee=29 orderOut=2965 next=1234567980
// [INFO] escrow FOO=20465 BAR=17658 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234567920 bar.BAR -> foo.FOO 60 round 1 in 3000 out 2965
// [INFO] round group=FOO>BAR:120:0 round=1 executor=keeper amountIn=4000 swapOut=3992 routerFee=5 executionFee=39 orderOut=3953 next=1234568040
// [INFO] escrow FOO=16465 BAR=21611 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234567920 foo.FOO -> bar.BAR 120 round 1 in 4000 out 3953
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=3500 swapOut=3491 routerFee=5 executionFee=34 orderOut=3457 next=1234568040
// [INFO] escrow FOO=12965 BAR=25068 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234567980 foo.FOO -> bar.BAR 60 round 2 in 3500 out 3457
// [INFO] round group=BAR>FOO:60:0 round=2 executor=keeper amountIn=3000 swapOut=2995 routerFee=4 executionFee=29 orderOut=2966 next=1234568040
// [INFO] escrow FOO=15931 BAR=22068 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234567980 bar.BAR -> foo.FOO 60 round 2 in 3000 out 2966
// [INFO] round group=BAR>FOO:180:0 round=1 executor=keeper amountIn=3000 swapOut=2994 routerFee=4 executionFee=29 orderOut=2965 next=1234568160
// [INFO] escrow FOO=18896 BAR=19068 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234567980 bar.BAR -> foo.FOO 180 round 1 in 3000 out 2965
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=9 orderOut=988 next=1234568100
// [INFO] escrow FOO=17896 BAR=20056 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568040 foo.FOO -> bar.BAR 60 round 3 in 1000 out 988
// [INFO] round group=BAR>FOO:60:0 round=3 executor=keeper amountIn=2200 swapOut=2195 routerFee=3 executionFee=21 orderOut=2174 next=1234568100
// [INFO] escrow FOO=20070 BAR=17856 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568040 bar.BAR -> foo.FOO 60 round 3 in 2200 out 2174
// [INFO] round group=FOO>BAR:120:0 round=2 executor=keeper amountIn=4000 swapOut=3992 routerFee=5 executionFee=39 orderOut=3953 next=1234568160
// [INFO] escrow FOO=16070 BAR=21809 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568040 foo.FOO -> bar.BAR 120 round 2 in 4000 out 3953
// [INFO] claim order=3 owner=carol paid=4447 claimedAmount=4447 debtX128=1008999087441840896616808142781998523004 status=active
// [INFO] log order=3 logs=[4-5]
// [INFO] escrow FOO=11623 BAR=21809 pendingExecutionFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=9 orderOut=988 next=1234568160
// [INFO] escrow FOO=10623 BAR=22797 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568100 foo.FOO -> bar.BAR 60 round 4 in 1000 out 988
// [INFO] round group=BAR>FOO:60:0 round=4 executor=keeper amountIn=1500 swapOut=1497 routerFee=2 executionFee=14 orderOut=1483 next=1234568160
// [INFO] escrow FOO=12106 BAR=21297 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568100 bar.BAR -> foo.FOO 60 round 4 in 1500 out 1483
// [INFO] round group=BAR>FOO:60:0 round=5 executor=keeper amountIn=1500 swapOut=1497 routerFee=2 executionFee=14 orderOut=1483 next=1234568220
// [INFO] escrow FOO=13589 BAR=19797 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568160 bar.BAR -> foo.FOO 60 round 5 in 1500 out 1483
// [INFO] round group=FOO>BAR:120:0 round=3 executor=keeper amountIn=4000 swapOut=3991 routerFee=5 executionFee=39 orderOut=3952 next=1234568280
// [INFO] escrow FOO=9589 BAR=23749 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568160 foo.FOO -> bar.BAR 120 round 3 in 4000 out 3952
// [INFO] round group=BAR>FOO:180:0 round=2 executor=keeper amountIn=3000 swapOut=2995 routerFee=4 executionFee=29 orderOut=2966 next=1234568340
// [INFO] escrow FOO=12555 BAR=20749 pendingExecutionFee=FOO:0,BAR:0
// [INFO] t 1234568160 bar.BAR -> foo.FOO 180 round 2 in 3000 out 2966
// [SCENARIO] 3. Keeper pages per group pay each group's owners in its output token
// [INFO] page group=FOO>BAR:60:0 after=0 max=50 examined=2 claimed=2 next=0
// [INFO] pay order=1 owner=alice paid=3951 claimedAmount=3951 debtX128=1344698690538142825189124055825367466469 status=completed
// [INFO] pay order=2 owner=bob paid=4939 claimedAmount=4939 debtX128=672300733502368421385495831540193480633 status=completed
// [INFO] escrow FOO=12555 BAR=11859 pendingExecutionFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0 out 8891
// [INFO] page group=BAR>FOO:60:0 after=0 max=50 examined=3 claimed=3 next=0
// [INFO] pay order=3 owner=carol paid=2965 claimedAmount=7412 debtX128=1681850754300176551705054199877081533122 status=completed
// [INFO] pay order=4 owner=dave paid=2075 claimedAmount=2075 debtX128=1008999087441840896616808142781998523004 status=completed
// [INFO] pay order=7 owner=alice paid=1581 claimedAmount=1581 debtX128=672738239402695342267091598892605754048 status=completed
// [INFO] escrow FOO=5934 BAR=11859 pendingExecutionFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:60:0 out 11071
// [INFO] page group=FOO>BAR:120:0 after=0 max=50 examined=1 claimed=1 next=0
// [INFO] pay order=5 owner=erin paid=11857 claimedAmount=11857 debtX128=1008767076737122074937174023731476862860 status=completed
// [INFO] escrow FOO=5934 BAR=2 pendingExecutionFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:120:0 out 11858
// [INFO] page group=BAR>FOO:180:0 after=0 max=50 examined=1 claimed=1 next=0
// [INFO] pay order=6 owner=frank paid=5930 claimedAmount=5930 debtX128=672738239402695342267091598892605754048 status=completed
// [INFO] escrow FOO=4 BAR=2 pendingExecutionFee=FOO:0,BAR:0
// [INFO] group gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:180:0 out 5931
// [SCENARIO] 4. Escrow: only rounding dust in both tokens; fees went to protocol_fee in both
// [INFO] dust FOO 4 BAR 2 protocol_fee FOO 188 BAR 230
// [SCENARIO] done
