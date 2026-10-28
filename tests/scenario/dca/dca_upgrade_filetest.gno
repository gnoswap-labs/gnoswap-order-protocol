// PKGPATH: gno.land/r/demo/main

// DCA order - implementation upgrade. A test-only implementation
// (gno.land/r/gnoswap/order/dca/impl/testonly, delegating to the v0 logic)
// registers with the proxy. Only admin can switch to it; an unknown path and
// a switch while the execution lock is held are rejected. After the switch
// every stored item (orders, execution logs, groups, pending protocol
// fees, config, indexes) reads back unchanged, and orders can be
// created, executed, claimed, and cancelled with exact amounts; switching
// back to v0 works the same way.

package main

import (
	"strings"
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	testonly "gno.land/r/gnoswap/order/dca/impl/testonly"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

const (
	v0Path       = "gno.land/r/gnoswap/order/dca/impl/v0"
	testonlyPath = "gno.land/r/gnoswap/order/dca/impl/testonly"
)

var (
	minuteID = h.FooBar(h.Minute)
	twoMinID = h.FooBar(120)
)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.Eq(v0Path, dca.GetImplementationPackagePath())

	println("[SCENARIO] 1. Build state under v0: config, two groups, logs, pending fees")
	h.SetExecutionFeeRate(0, cur, 20)
	h.SetProtocolFeeRate(0, cur, 100)
	h.SetMinExecutionGapRate(0, cur, 4000)
	h.SetMaxClaimBatchSize(0, cur, 20)
	dca.AddAllowedInterval(cross(cur), 120)
	dca.SetOrderLimits(cross(cur), 5, 500)
	dca.SetSlotStep(cross(cur), h.Day, 6*h.Hour)

	alice, bob, carol, dave := h.User("alice"), h.User("bob"), h.User("carol"), h.User("dave")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 4)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 2500, 3)

	testing.SetRealm(carol)

	carolOrder := h.Create(0, cur, h.FooPath, h.BarPath, 120, 0, 700, 3)

	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID)
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder) // releases alice's round-1 log

	// GnoSwap protocol fee halt: the next round's fee stays pending in DCA.
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(minuteID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, minuteID)
	h.Ok(dca.GetPendingProtocolFeeAmount(h.BarPath) > 0, "pending protocol fee")

	before := snapshot()
	h.Ok(!strings.Contains(before, "%!"), before)
	println("[INFO] pending protocol fee", h.PendingProtocolFee(h.BarPath))

	println("[SCENARIO] 2. Only admin upgrades; unknown paths are rejected")
	testing.SetRealm(alice)
	h.Aborts("unauthorized", func() { dca.UpgradeImpl(cross(cur), testonlyPath) })
	testing.SetRealm(h.AdminRealm)
	h.Aborts("initializer not found", func() { dca.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/dca/impl/v9") })
	// v0 does not know the test hook value.
	h.Aborts("[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMaxClaimBatchSize(cross(cur), testonly.LockHook) })
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Eq(before, snapshot())

	println("[SCENARIO] 3. Admin upgrades to testonly; all stored data reads back unchanged")
	dca.UpgradeImpl(cross(cur), testonlyPath)
	h.Eq(testonlyPath, dca.GetImplementationPackagePath())
	h.Eq(before, snapshot())
	h.CheckAll()

	println("[SCENARIO] 4. Under testonly: rounds, claims, cancels, new orders, fees all exact")
	h.SetProtocolFeeHalted(0, cur, false)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID) // forwards the pending protocol fee too
	h.Eq(int64(0), dca.GetPendingProtocolFeeAmount(h.BarPath))
	h.SkipToNext(twoMinID)
	h.Execute(0, cur, twoMinID)

	testing.SetRealm(dave)

	daveOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 333, 2)
	h.Eq(uint64(4), daveOrder.ID) // the order ID sequence continues
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Ok(!h.OrderExists(bobOrder.ID), "bob completed under testonly")
	testing.SetRealm(carol)
	h.Cancel(0, cur, carolOrder)

	testing.SetRealm(h.AdminRealm)
	h.SetMaxClaimBatchSize(0, cur, 30)
	h.SetProtocolFeeRate(0, cur, 250)
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Execute(0, cur, minuteID)
	h.ClaimGroupAll(0, cur, minuteID, 0, 10)

	println("[SCENARIO] 5. The execution lock blocks UpgradeImpl (021) and entry points (017)")
	testing.SetRealm(h.AdminRealm)
	dca.SetMaxClaimBatchSize(cross(cur), testonly.LockHook)
	h.Aborts("[GNOSWAP-ORDER-DCA-021]", func() { dca.UpgradeImpl(cross(cur), v0Path) })
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.SetProtocolFeeRate(cross(cur), 0) })
	testing.SetRealm(dave)
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.Claim(cross(cur), daveOrder.ID) })
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.CancelOrder(cross(cur), daveOrder.ID) })
	h.Fund(0, cur, h.FooPath, 1000)
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 500, 2) })
	testing.SetRealm(h.KeeperRealm)
	h.SkipToNext(minuteID)
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.ExecuteGroup(cross(cur), minuteID, 0, 0) })
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.ClaimGroupOrders(cross(cur), minuteID, 0, 10) })
	testing.SetRealm(h.AdminRealm)
	dca.SetMaxClaimBatchSize(cross(cur), testonly.UnlockHook)
	h.Eq(testonlyPath, dca.GetImplementationPackagePath())
	h.CheckAll()

	println("[SCENARIO] 6. Roll back to v0: data unchanged, orders keep working")

	mid := snapshot()

	dca.UpgradeImpl(cross(cur), v0Path)
	h.Eq(v0Path, dca.GetImplementationPackagePath())
	h.Eq(mid, snapshot())

	g := h.ModelGroup(minuteID)
	testing.SetRealm(h.KeeperRealm)

	for g.OrderAmount() > 0 {
		h.SkipToNext(minuteID)
		h.Execute(0, cur, minuteID)
	}

	h.ClaimGroupAll(0, cur, minuteID, 0, 10)

	for _, o := range h.Orders() {
		h.Ok(!h.OrderExists(o.ID), "all orders settled")
	}

	h.Eq(int64(0), h.Escrow(h.FooPath))
	println("[INFO] total paid", h.TotalPaid(h.BarPath), "dust", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

// snapshot serializes everything the getters expose.
func snapshot() string {
	config := h.Config()
	s := ufmt.Sprintf("config %d %d %d %d %d %d %s slotStep(day) %d\n", config.ExecutionFeeRate(),
		config.ProtocolFeeRate(), config.MinAmountPerExecution(), config.MaxExecutionCount(),
		config.MinExecutionGapRate(), config.MaxClaimBatchSize(), h.JoinInt64s(config.AllowedIntervals()), config.SlotStep(h.Day))
	s += ufmt.Sprintf("pending protocol %d\n", dca.GetPendingProtocolFeeAmount(h.BarPath))
	s += "groups " + h.GroupIDs(100) + "\n"
	s += "due " + h.DueIDs(dca.GetExecutableGroups("", 100)) + "\n"

	for _, gid := range strings.Split(h.GroupIDs(100), ",") {
		group := h.MustGroup(dca.GetGroup(gid))
		s += ufmt.Sprintf("group %s round %d amount %d acc %s next %d active %d marks %d slot %d\n", gid, group.Round(),
			group.OrderAmount(), group.AccumulatedOutputPerAmountX128().ToString(), group.NextExecutionTimestamp(),
			group.ActiveOrderCount(), group.RoundMarkCount(), group.SlotOffset())

		ids, err := dca.GetOrderIDsByGroup(gid, 0, 100)
		if err != nil {
			panic(err.Error())
		}

		for _, id := range ids {
			o := h.MustOrder(dca.GetOrder(id))

			ownerIDs, err := dca.GetOrderIDsByOwner(o.Owner(), 0, 100)
			if err != nil {
				panic(err.Error())
			}

			s += ufmt.Sprintf("  order %d %s %d %d %d %s %s %d %d logs %d claimable %d owner orders %s\n", id, o.Owner().String(),
				o.AmountPerExecution(), o.StartRound(), o.EndRound(), o.DebtX128().ToString(), o.ClaimedAmount().ToString(),
				o.CreatedTimestamp(), o.CreatedHeight(), o.ExecutionLogCount(), dca.GetClaimableAmount(id), h.JoinUint64s(ownerIDs))

			for _, l := range h.ExecutionLogs(id) {
				s += ufmt.Sprintf("    log %d-%d %d\n", l.FirstRound(), l.LastRound(), l.AmountIn())
			}
		}
	}

	return s
}

// Output:
// [INFO] keeper granted=keeper
// [SCENARIO] 1. Build state under v0: config, two groups, logs, pending fees
// [INFO] config executionFeeRate=20
// [INFO] config protocolFeeRate=100
// [INFO] config minExecutionGapRate=4000
// [INFO] config maxClaimBatchSize=20
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-4 deposit=4000 next=1234567920
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=4000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=2 owner=bob group=FOO>BAR:60:0 amountPerExecution=2500 rounds=1-3 deposit=7500 next=1234567920
// [INFO] log order=2 logs=[1-3]
// [INFO] escrow FOO=11500 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=3 owner=carol group=FOO>BAR:120:0 amountPerExecution=700 rounds=1-3 deposit=2100 next=1234567920
// [INFO] log order=3 logs=[1-3]
// [INFO] escrow FOO=13600 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=3500 swapOut=3492 routerFee=5 executionFee=6 protocolFee=34 orderOut=3452 next=1234567980
// [INFO] escrow FOO=10100 BAR=3452 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:120:0 round=1 executor=keeper amountIn=700 swapOut=697 routerFee=1 executionFee=1 protocolFee=6 orderOut=690 next=1234568040
// [INFO] escrow FOO=9400 BAR=4142 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=1 owner=alice paid=986 claimedAmount=986 debtX128=335615637317451307393019755672703961698 status=active
// [INFO] log order=1 logs=[1-3 4]
// [INFO] escrow FOO=9400 BAR=3156 pendingProtocolFee=FOO:0,BAR:0
// [INFO] halt protocolFee=true
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=3500 swapOut=3491 routerFee=5 executionFee=6 protocolFee=34 orderOut=3451 next=1234568040
// [INFO] escrow FOO=5900 BAR=6641 pendingProtocolFee=FOO:0,BAR:34
// [INFO] pending protocol fee 34
// [SCENARIO] 2. Only admin upgrades; unknown paths are rejected
// [EXPECT] abort contains="unauthorized"
// [EXPECT] abort contains="initializer not found"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [SCENARIO] 3. Admin upgrades to testonly; all stored data reads back unchanged
// [SCENARIO] 4. Under testonly: rounds, claims, cancels, new orders, fees all exact
// [INFO] halt protocolFee=false
// [INFO] round group=FOO>BAR:60:0 round=3 executor=keeper amountIn=3500 swapOut=3490 routerFee=5 executionFee=6 protocolFee=34 orderOut=3450 next=1234568100
// [INFO] escrow FOO=2400 BAR=10057 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:120:0 round=2 executor=keeper amountIn=700 swapOut=697 routerFee=1 executionFee=1 protocolFee=6 orderOut=690 next=1234568160
// [INFO] escrow FOO=1700 BAR=10747 pendingProtocolFee=FOO:0,BAR:0
// [INFO] create order=4 owner=dave group=FOO>BAR:60:0 amountPerExecution=333 rounds=4-5 deposit=666 next=1234568100
// [INFO] log order=4 logs=[4-5]
// [INFO] escrow FOO=2366 BAR=10747 pendingProtocolFee=FOO:0,BAR:0
// [INFO] claim order=2 owner=bob paid=7394 claimedAmount=7394 debtX128=1006555241352135974924662088783170369485 status=completed
// [INFO] escrow FOO=2366 BAR=3353 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=3 owner=carol refund=700 paid=1379 claimedAmount=1379
// [INFO] escrow FOO=1666 BAR=1974 pendingProtocolFee=FOO:0,BAR:0
// [INFO] config maxClaimBatchSize=30
// [INFO] config protocolFeeRate=250
// [INFO] round group=FOO>BAR:60:0 round=4 executor=keeper amountIn=1333 swapOut=1329 routerFee=1 executionFee=2 protocolFee=33 orderOut=1294 next=1234568160
// [INFO] escrow FOO=333 BAR=3268 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=10 examined=2 claimed=2 next=0
// [INFO] pay order=1 owner=alice paid=2942 claimedAmount=3928 debtX128=1336881860103594618376730162314084147147 status=completed
// [INFO] pay order=4 owner=dave paid=323 claimedAmount=323 debtX128=1336881860103594618376730162314084147147 status=active
// [INFO] log order=4 logs=[4-5]
// [INFO] escrow FOO=333 BAR=3 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] 5. The execution lock blocks UpgradeImpl (021) and entry points (017)
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-021]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-017]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-017]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-017]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-017]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-017]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-017]"
// [SCENARIO] 6. Roll back to v0: data unchanged, orders keep working
// [INFO] round group=FOO>BAR:60:0 round=5 executor=keeper amountIn=333 swapOut=331 routerFee=0 executionFee=0 protocolFee=8 orderOut=323 next=1234568220
// [INFO] escrow FOO=0 BAR=326 pendingProtocolFee=FOO:0,BAR:0
// [INFO] page group=FOO>BAR:60:0 after=0 max=10 examined=1 claimed=1 next=0
// [INFO] pay order=4 owner=dave paid=322 claimedAmount=645 debtX128=1666945537327207602456820247000153613514 status=completed
// [INFO] escrow FOO=0 BAR=4 pendingProtocolFee=FOO:0,BAR:0
// [INFO] total paid 13346 dust 4
// [SCENARIO] done
