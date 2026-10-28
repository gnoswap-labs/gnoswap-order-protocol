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

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 50)
	h.SetProtocolFeeRate(0, cur, 300)

	println("[SCENARIO] 1. Four orders, different sizes and lengths")

	apes := []int64{1000, 3333, 7, 25_000}
	counts := []int64{5, 3, 4, 2}
	orders := []*h.Order{}
	users := []runtime.Realm{}

	for i := range apes {
		users = append(users, h.User(ufmt.Sprintf("user%d", i)))
		testing.SetRealm(users[i])
		orders = append(orders, h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, apes[i], counts[i]))
	}

	g := h.ModelGroup(groupID)
	stranger := h.User("stranger")

	println("[SCENARIO] 2. After every round each owner claims exactly the new output")

	for g.OrderAmount() > 0 {
		h.SkipToNext(groupID)
		testing.SetRealm(h.KeeperRealm)
		_, out := h.Execute(0, cur, groupID)
		paidRound := int64(0)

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

		h.Ok(paidRound <= out && out-paidRound <= int64(len(orders)), "a round's claims pay its output minus dust")
		println("[INFO] round", g.Round, "out", out, "claimed", paidRound)
	}

	println("[SCENARIO] 3. Every order completed; per-order totals match the pro-rata split")

	for _, o := range orders {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq(o.Paid, h.BalanceOf(h.BarPath, o.Owner))
		println("[INFO] order", o.ID, "paid", o.Paid, "pro-rata floor", o.FloorSum, "claims", o.Settled)
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))

	dust := h.Escrow(h.BarPath)
	h.Eq(g.TotalOut-h.TotalPaid(h.BarPath), dust)
	println("[INFO] total out", g.TotalOut, "paid", h.TotalPaid(h.BarPath), "dust", dust)

	println("[SCENARIO] done")
}

// Output:
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=50
// [INFO] config protocolFeeRate=300
// [SCENARIO] 1. Four orders, different sizes and lengths
// [INFO] create order=1 owner=user0 group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-5 deposit=5000 next=1234567920
// [INFO] log order=1 logs=[1-3 4-5]
// [INFO] escrow FOO=5000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=user1 group=FOO>BAR:60:0 amountPerExecution=3333 rounds=1-3 deposit=9999 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=14999 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=user2 group=FOO>BAR:60:0 amountPerExecution=7 rounds=1-4 deposit=28 next=1234567920
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=15027 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=4 owner=user3 group=FOO>BAR:60:0 amountPerExecution=25000 rounds=1-2 deposit=50000 next=1234567920
// [INFO] log order=4 logs=[1-2]
// [INFO] escrow FOO=65027 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 2. After every round each owner claims exactly the new output
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=29340 swapOut=29248 routerFee=43 executionFee=146 protocolFee=877 orderOut=28225 next=1234567980
// [INFO] escrow FOO=35687 BAR=28225 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=961 claimedAmount=961 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=1 logs=[1-3 4-5]
// [INFO] escrow FOO=35687 BAR=27264 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=0 claimedAmount=961 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=1 logs=[1-3 4-5]
// [INFO] escrow FOO=35687 BAR=27264 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=user1 paid=3206 claimedAmount=3206 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=35687 BAR=24058 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=user1 paid=0 claimedAmount=3206 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=35687 BAR=24058 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=6 claimedAmount=6 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=35687 BAR=24052 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=0 claimedAmount=6 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=35687 BAR=24052 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=4 owner=user3 paid=24049 claimedAmount=24049 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=4 logs=[1-2]
// [INFO] escrow FOO=35687 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=4 owner=user3 paid=0 claimedAmount=24049 debtX128=327350709145994823832779423816007422234 status=active
// [INFO] log order=4 logs=[1-2]
// [INFO] escrow FOO=35687 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 1 out 28225 claimed 28222
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=29340 swapOut=29180 routerFee=43 executionFee=145 protocolFee=875 orderOut=28160 next=1234568040
// [INFO] escrow FOO=6347 BAR=28163 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=959 claimedAmount=1920 debtX128=653947554834257507238663164282217130298 status=active
// [INFO] log order=1 logs=[1-3 4-5]
// [INFO] escrow FOO=6347 BAR=27204 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=0 claimedAmount=1920 debtX128=653947554834257507238663164282217130298 status=active
// [INFO] log order=1 logs=[1-3 4-5]
// [INFO] escrow FOO=6347 BAR=27204 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=user1 paid=3198 claimedAmount=6404 debtX128=653947554834257507238663164282217130298 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=6347 BAR=24006 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=user1 paid=0 claimedAmount=6404 debtX128=653947554834257507238663164282217130298 status=active
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=6347 BAR=24006 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=6 claimedAmount=12 debtX128=653947554834257507238663164282217130298 status=active
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=6347 BAR=24000 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=0 claimedAmount=12 debtX128=653947554834257507238663164282217130298 status=active
// [INFO] log order=3 logs=[1-3 4]
// [INFO] escrow FOO=6347 BAR=24000 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=4 owner=user3 paid=23994 claimedAmount=48043 debtX128=653947554834257507238663164282217130298 status=completed
// [INFO] escrow FOO=6347 BAR=6 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 2 out 28160 claimed 28157
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=4340 swapOut=4310 routerFee=6 executionFee=21 protocolFee=129 orderOut=4160 next=1234568100
// [INFO] escrow FOO=2007 BAR=4166 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=958 claimedAmount=2878 debtX128=980116828196263039037658179700686199343 status=active
// [INFO] log order=1 logs=[4-5]
// [INFO] escrow FOO=2007 BAR=3208 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=0 claimedAmount=2878 debtX128=980116828196263039037658179700686199343 status=active
// [INFO] log order=1 logs=[4-5]
// [INFO] escrow FOO=2007 BAR=3208 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=user1 paid=3194 claimedAmount=9598 debtX128=980116828196263039037658179700686199343 status=completed
// [INFO] escrow FOO=2007 BAR=14 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=6 claimedAmount=18 debtX128=980116828196263039037658179700686199343 status=active
// [INFO] log order=3 logs=[4]
// [INFO] escrow FOO=2007 BAR=8 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=0 claimedAmount=18 debtX128=980116828196263039037658179700686199343 status=active
// [INFO] log order=3 logs=[4]
// [INFO] escrow FOO=2007 BAR=8 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 3 out 4160 claimed 4158
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1007 swapOut=999 routerFee=1 executionFee=4 protocolFee=29 orderOut=966 next=1234568160
// [INFO] escrow FOO=1000 BAR=974 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=959 claimedAmount=3837 debtX128=1306544600237600234375910285737516479647 status=active
// [INFO] log order=1 logs=[4-5]
// [INFO] escrow FOO=1000 BAR=15 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=0 claimedAmount=3837 debtX128=1306544600237600234375910285737516479647 status=active
// [INFO] log order=1 logs=[4-5]
// [INFO] escrow FOO=1000 BAR=15 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=3 owner=user2 paid=6 claimedAmount=24 debtX128=1306544600237600234375910285737516479647 status=completed
// [INFO] escrow FOO=1000 BAR=9 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 4 out 966 claimed 965
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=1000 swapOut=992 routerFee=1 executionFee=4 protocolFee=29 orderOut=959 next=1234568220
// [INFO] escrow FOO=0 BAR=968 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=user0 paid=958 claimedAmount=4795 debtX128=1632875390114780220837286534264582194433 status=completed
// [INFO] escrow FOO=0 BAR=10 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round 5 out 959 claimed 958
// [SCENARIO] 3. Every order completed; per-order totals match the pro-rata split
// [INFO] order 1 paid 4795 pro-rata floor 4796 claims 5
// [INFO] order 2 paid 9598 pro-rata floor 9598 claims 3
// [INFO] order 3 paid 24 pro-rata floor 24 claims 4
// [INFO] order 4 paid 48043 pro-rata floor 48043 claims 2
// [INFO] total out 62470 paid 62460 dust 10
// [SCENARIO] done
