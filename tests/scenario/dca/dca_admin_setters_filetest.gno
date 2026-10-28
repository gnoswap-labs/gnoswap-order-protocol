// PKGPATH: gno.land/r/demo/main

// DCA order - admin setter matrix. Every admin entry point rejects a
// non-admin caller ("unauthorized") before validating its input, rejects
// out-of-bound values with its error code, accepts both bounds, and leaves
// the config unchanged when it rejects. Both fee rates share the router
// swap fee's bounds [0, 1000] and default 15. The order limits take effect
// on new orders.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

type badValue struct {
	name string
	code string
	call func()
}

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)

	println("[SCENARIO] 0. Deployment defaults")
	h.Eq("execution 15 protocol 15 min 1 max 1000 intervals [60 3600 86400 604800 2592000] gap 5000 batch 50 slotStep(day) 3600 slotStep(week) 86400", config())

	println("[SCENARIO] 1. Non-admin callers are rejected by every admin entry point")

	nonAdmin := map[string]func(){
		"SetProtocolFeeRate":     func() { dca.SetProtocolFeeRate(cross(cur), 1) },
		"SetExecutionFeeRate":    func() { dca.SetExecutionFeeRate(cross(cur), 1) },
		"SetOrderLimits":         func() { dca.SetOrderLimits(cross(cur), 1, 1) },
		"AddAllowedInterval":     func() { dca.AddAllowedInterval(cross(cur), 120) },
		"RemoveAllowedInterval":  func() { dca.RemoveAllowedInterval(cross(cur), 60) },
		"SetMinExecutionGapRate": func() { dca.SetMinExecutionGapRate(cross(cur), 1) },
		"SetMaxClaimBatchSize":   func() { dca.SetMaxClaimBatchSize(cross(cur), 1) },
		"SetSlotStep":            func() { dca.SetSlotStep(cross(cur), h.Day, h.Day) },
		"UpgradeImpl":            func() { dca.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/dca/impl/v0") },
		// An invalid value still reports the caller first.
		"SetProtocolFeeRate(-1)":  func() { dca.SetProtocolFeeRate(cross(cur), -1) },
		"SetExecutionFeeRate(-1)": func() { dca.SetExecutionFeeRate(cross(cur), -1) },
	}

	before := config()

	testing.SetRealm(h.KeeperRealm)

	for name, call := range nonAdmin {
		h.Aborts("unauthorized", call)
		h.Eq(before, config())
		println("[INFO]", name, "rejected for non-admin")
	}

	println("[SCENARIO] 2. Out-of-bound values are rejected with their error code; the config is unchanged")
	testing.SetRealm(h.AdminRealm)

	bad := []badValue{
		{"protocolFeeRate -1", "[GNOSWAP-ORDER-DCA-027]", func() { dca.SetProtocolFeeRate(cross(cur), -1) }},
		{"protocolFeeRate 1001", "[GNOSWAP-ORDER-DCA-027]", func() { dca.SetProtocolFeeRate(cross(cur), 1001) }},
		{"executionFeeRate -1", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetExecutionFeeRate(cross(cur), -1) }},
		{"executionFeeRate 1001", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetExecutionFeeRate(cross(cur), 1001) }},
		{"minAmountPerExecution 0", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetOrderLimits(cross(cur), 0, 10) }},
		{"maxExecutionCount 0", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetOrderLimits(cross(cur), 1, 0) }},
		{"maxExecutionCount 10001", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetOrderLimits(cross(cur), 1, 10_001) }},
		{"interval 59", "[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 59) }},
		{"interval 1y+1", "[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 365*h.Day+1) }},
		{"interval duplicate", "[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), h.Hour) }},
		{"remove unknown interval", "[GNOSWAP-ORDER-DCA-003]", func() { dca.RemoveAllowedInterval(cross(cur), 120) }},
		{"minExecutionGapRate -1", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMinExecutionGapRate(cross(cur), -1) }},
		{"minExecutionGapRate 10001", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMinExecutionGapRate(cross(cur), 10_001) }},
		{"maxClaimBatchSize 0", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMaxClaimBatchSize(cross(cur), 0) }},
		{"maxClaimBatchSize 501", "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMaxClaimBatchSize(cross(cur), 501) }},
		{"slotStep unknown interval", "[GNOSWAP-ORDER-DCA-003]", func() { dca.SetSlotStep(cross(cur), 120, 60) }},
		{"slotStep 0", "[GNOSWAP-ORDER-DCA-029]", func() { dca.SetSlotStep(cross(cur), h.Day, 0) }},
		{"slotStep -3600", "[GNOSWAP-ORDER-DCA-029]", func() { dca.SetSlotStep(cross(cur), h.Day, -h.Hour) }},
		{"slotStep not a divisor", "[GNOSWAP-ORDER-DCA-029]", func() { dca.SetSlotStep(cross(cur), h.Day, 7*h.Hour) }},
		{"slotStep above interval", "[GNOSWAP-ORDER-DCA-029]", func() { dca.SetSlotStep(cross(cur), h.Day, 2*h.Day) }},
		{"upgrade unknown version", "initializer not found", func() { dca.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/dca/impl/v9") }},
	}

	for _, b := range bad {
		h.Aborts(b.code, b.call)
		h.Eq(before, config())
		println("[INFO]", b.name, "->", b.code)
	}

	println("[SCENARIO] 3. Both bounds are accepted")
	h.SetProtocolFeeRate(0, cur, 1000)
	h.SetProtocolFeeRate(0, cur, 0)
	h.SetExecutionFeeRate(0, cur, 1000)
	h.SetExecutionFeeRate(0, cur, 0)
	h.SetMinExecutionGapRate(0, cur, 10_000)
	h.SetMinExecutionGapRate(0, cur, 0)
	h.SetMaxClaimBatchSize(0, cur, 500)
	h.SetMaxClaimBatchSize(0, cur, 1)
	dca.AddAllowedInterval(cross(cur), 365*h.Day)
	dca.AddAllowedInterval(cross(cur), 61)
	dca.RemoveAllowedInterval(cross(cur), 61)
	dca.SetSlotStep(cross(cur), h.Day, h.Day)
	h.Eq(h.Day, h.Config().SlotStep(h.Day))
	dca.SetSlotStep(cross(cur), h.Day, 1)
	h.Eq(int64(1), h.Config().SlotStep(h.Day))
	dca.SetOrderLimits(cross(cur), 1, 10_000)
	h.Eq(int64(10_000), h.Config().MaxExecutionCount())
	println("[INFO] config:", config())

	println("[SCENARIO] 4. Order limits apply to new orders")
	dca.SetOrderLimits(cross(cur), 100, 3)
	testing.SetRealm(h.User("alice"))
	h.Fund(0, cur, h.FooPath, 1000)
	h.Aborts("[GNOSWAP-ORDER-DCA-004] invalid amount || amountPerExecution(99) must be >= 100", func() {
		dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 99, 3)
	})
	h.Aborts("[GNOSWAP-ORDER-DCA-005] invalid number of executions || executionCount(4) must be in [1, 3]", func() {
		dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 100, 4)
	})
	h.Aborts("[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 100, 0) })
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100, 3)

	println("[SCENARIO] done")
}

func config() string {
	c := h.Config()

	return ufmt.Sprintf("execution %d protocol %d min %d max %d intervals %s gap %d batch %d slotStep(day) %d slotStep(week) %d",
		c.ExecutionFeeRate(), c.ProtocolFeeRate(), c.MinAmountPerExecution(), c.MaxExecutionCount(),
		h.JoinInt64s(c.AllowedIntervals()), c.MinExecutionGapRate(), c.MaxClaimBatchSize(), c.SlotStep(h.Day), c.SlotStep(7*h.Day))
}

// Output:
// [INFO] keeper granted=keeper
// [SCENARIO] 0. Deployment defaults
// [SCENARIO] 1. Non-admin callers are rejected by every admin entry point
// [EXPECT] abort contains="unauthorized"
// [INFO] SetProtocolFeeRate rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] SetExecutionFeeRate rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] SetOrderLimits rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] AddAllowedInterval rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] RemoveAllowedInterval rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] SetMinExecutionGapRate rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] SetMaxClaimBatchSize rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] SetSlotStep rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] UpgradeImpl rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] SetProtocolFeeRate(-1) rejected for non-admin
// [EXPECT] abort contains="unauthorized"
// [INFO] SetExecutionFeeRate(-1) rejected for non-admin
// [SCENARIO] 2. Out-of-bound values are rejected with their error code; the config is unchanged
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-027]"
// [INFO] protocolFeeRate -1 -> [GNOSWAP-ORDER-DCA-027]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-027]"
// [INFO] protocolFeeRate 1001 -> [GNOSWAP-ORDER-DCA-027]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] executionFeeRate -1 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] executionFeeRate 1001 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] minAmountPerExecution 0 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] maxExecutionCount 0 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] maxExecutionCount 10001 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [INFO] interval 59 -> [GNOSWAP-ORDER-DCA-003]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [INFO] interval 1y+1 -> [GNOSWAP-ORDER-DCA-003]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [INFO] interval duplicate -> [GNOSWAP-ORDER-DCA-003]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [INFO] remove unknown interval -> [GNOSWAP-ORDER-DCA-003]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] minExecutionGapRate -1 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] minExecutionGapRate 10001 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] maxClaimBatchSize 0 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-012]"
// [INFO] maxClaimBatchSize 501 -> [GNOSWAP-ORDER-DCA-012]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-003]"
// [INFO] slotStep unknown interval -> [GNOSWAP-ORDER-DCA-003]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-029]"
// [INFO] slotStep 0 -> [GNOSWAP-ORDER-DCA-029]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-029]"
// [INFO] slotStep -3600 -> [GNOSWAP-ORDER-DCA-029]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-029]"
// [INFO] slotStep not a divisor -> [GNOSWAP-ORDER-DCA-029]
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-029]"
// [INFO] slotStep above interval -> [GNOSWAP-ORDER-DCA-029]
// [EXPECT] abort contains="initializer not found"
// [INFO] upgrade unknown version -> initializer not found
// [SCENARIO] 3. Both bounds are accepted
// [INFO] config protocolFeeRate=1000
// [INFO] config protocolFeeRate=0
// [INFO] config executionFeeRate=1000
// [INFO] config executionFeeRate=0
// [INFO] config minExecutionGapRate=10000
// [INFO] config minExecutionGapRate=0
// [INFO] config maxClaimBatchSize=500
// [INFO] config maxClaimBatchSize=1
// [INFO] config: execution 0 protocol 0 min 1 max 10000 intervals [60 3600 86400 604800 2592000 31536000] gap 0 batch 1 slotStep(day) 1 slotStep(week) 86400
// [SCENARIO] 4. Order limits apply to new orders
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-004] invalid amount || amountPerExecution(99) must be >= 100"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-005] invalid number of executions || executionCount(4) must be in [1, 3]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-005]"
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=100 rounds=1-3 deposit=300 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=300 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] done
