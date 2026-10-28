// PKGPATH: gno.land/r/demo/main

// DCA order - implementation upgrade. A test-only implementation
// (gno.land/r/gnoswap/order/dca/impl/testonly, delegating to the v0 logic)
// registers with the proxy. Only admin can switch to it; an unknown path and
// a switch while the execution lock is held are rejected. After the switch
// every stored item (orders, execution logs, groups, pending creation and
// protocol fees, config, indexes) reads back unchanged, and orders can be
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
	h.SetCreationFeeRate(0, cur, 40)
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
	h.Ok(dca.GetPendingCreationFeeAmount(h.FooPath) > 0, "pending creation fee")

	before := snapshot()
	h.Ok(!strings.Contains(before, "%!"), before)
	println("[INFO] pending protocol fee", h.PendingProtocolFee(h.BarPath), "pending creation fee", h.CreationFees(h.FooPath))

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
	testing.SetRealm(h.AdminRealm)
	h.WithdrawAllCreationFees(0, cur)

	println("[SCENARIO] 5. The execution lock blocks UpgradeImpl (021) and entry points (017)")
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
	s := ufmt.Sprintf("config %d %d %d %d %d %d %d %s slotStep(day) %d\n", config.CreationFeeRate(), config.ExecutionFeeRate(),
		config.ProtocolFeeRate(), config.MinAmountPerExecution(), config.MaxExecutionCount(),
		config.MinExecutionGapRate(), config.MaxClaimBatchSize(), h.JoinInt64s(config.AllowedIntervals()), config.SlotStep(h.Day))
	s += ufmt.Sprintf("pending creation %d protocol %d\n", dca.GetPendingCreationFeeAmount(h.FooPath),
		dca.GetPendingProtocolFeeAmount(h.BarPath))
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
				s += ufmt.Sprintf("    log %d %d\n", l.Round(), l.AmountIn())
			}
		}
	}

	return s
}

// Output:
// [SCENARIO] 1. Build state under v0: config, two groups, logs, pending fees
// [INFO] pending protocol fee 34 pending creation fee 55
// [SCENARIO] 2. Only admin upgrades; unknown paths are rejected
// [SCENARIO] 3. Admin upgrades to testonly; all stored data reads back unchanged
// [SCENARIO] 4. Under testonly: rounds, claims, cancels, new orders, fees all exact
// [SCENARIO] 5. The execution lock blocks UpgradeImpl (021) and entry points (017)
// [SCENARIO] 6. Roll back to v0: data unchanged, orders keep working
// [INFO] total paid 13342 dust 5
// [SCENARIO] done
