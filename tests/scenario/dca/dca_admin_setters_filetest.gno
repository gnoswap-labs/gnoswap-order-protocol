// PKGPATH: gno.land/r/demo/main

// DCA order - admin setter matrix. Every admin entry point rejects a
// non-admin caller ("unauthorized") before validating its input, rejects
// out-of-bound values with its error code, accepts both bounds, and leaves
// the config unchanged when it rejects. The execution fee rate, which new
// orders snapshot, shares the router swap fee's bounds [0, 1000] and
// default 15, and SetProtocolFeeRate no longer exists. The order limits
// and the fee rate take effect on new orders.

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

var before string

func main(cur realm) {
	setup(cur)
	checkDeploymentDefaults()
	rejectNonAdminCallers(cur)
	rejectOutOfBoundValues(cur)
	acceptBothBounds(cur)
	applyOrderLimitsToNewOrders(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	println()
}

func checkDeploymentDefaults() {
	println("[SCENARIO] 0. Deployment defaults")
	h.Eq("execution 15 min 1 max 1000 intervals [60 3600 86400 604800 2592000] gap 5000 batch 50 slotStep(day) 3600 slotStep(week) 86400", config())
	printConfig("GetConfig at deployment")
	println()
}

func rejectNonAdminCallers(cur realm) {
	println("[SCENARIO] 1. Non-admin callers are rejected by every admin entry point")

	nonAdmin := map[string]func(){
		"SetExecutionFeeRate 1 bps":                func() { dca.SetExecutionFeeRate(cross(cur), 1) },
		"SetOrderLimits min 1, max 1":              func() { dca.SetOrderLimits(cross(cur), 1, 1) },
		"AddAllowedInterval 120s":                  func() { dca.AddAllowedInterval(cross(cur), 120) },
		"RemoveAllowedInterval 60s":                func() { dca.RemoveAllowedInterval(cross(cur), 60) },
		"SetMinExecutionGapRate 1 bps":             func() { dca.SetMinExecutionGapRate(cross(cur), 1) },
		"SetMaxClaimBatchSize 1":                   func() { dca.SetMaxClaimBatchSize(cross(cur), 1) },
		"SetSlotStep interval 86400s, step 86400s": func() { dca.SetSlotStep(cross(cur), h.Day, h.Day) },
		"UpgradeImpl to impl/v0":                   func() { dca.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/dca/impl/v0") },
		// An invalid value still reports the caller first.
		"SetExecutionFeeRate -1 bps": func() { dca.SetExecutionFeeRate(cross(cur), -1) },
	}

	before = config()

	testing.SetRealm(h.KeeperRealm)

	for name, call := range nonAdmin {
		h.Info(name + " by keeper (not admin)")
		h.Aborts("unauthorized", call)
		h.Eq(before, config())
	}

	h.Info("Config unchanged after every rejection")
	println()
}

func rejectOutOfBoundValues(cur realm) {
	println("[SCENARIO] 2. Out-of-bound values are rejected with their error code; the config is unchanged")
	testing.SetRealm(h.AdminRealm)

	bad := []badValue{
		{"SetExecutionFeeRate(-1)", "[GNOSWAP-ORDER-DCA-018] invalid execution fee rate", func() { dca.SetExecutionFeeRate(cross(cur), -1) }},
		{"SetExecutionFeeRate(1001)", "[GNOSWAP-ORDER-DCA-018] invalid execution fee rate", func() { dca.SetExecutionFeeRate(cross(cur), 1001) }},
		{"SetOrderLimits(minAmountPerExecution 0, maxExecutionCount 10)", "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetOrderLimits(cross(cur), 0, 10) }},
		{"SetOrderLimits(minAmountPerExecution 1, maxExecutionCount 0)", "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetOrderLimits(cross(cur), 1, 0) }},
		{"SetOrderLimits(minAmountPerExecution 1, maxExecutionCount 10001)", "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetOrderLimits(cross(cur), 1, 10_001) }},
		{"AddAllowedInterval(59s)", "[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 59) }},
		{"AddAllowedInterval(1 year + 1s)", "[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), 365*h.Day+1) }},
		{"AddAllowedInterval(3600s, already allowed)", "[GNOSWAP-ORDER-DCA-003]", func() { dca.AddAllowedInterval(cross(cur), h.Hour) }},
		{"RemoveAllowedInterval(120s, not allowed)", "[GNOSWAP-ORDER-DCA-003]", func() { dca.RemoveAllowedInterval(cross(cur), 120) }},
		{"SetMinExecutionGapRate(-1)", "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetMinExecutionGapRate(cross(cur), -1) }},
		{"SetMinExecutionGapRate(10001)", "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetMinExecutionGapRate(cross(cur), 10_001) }},
		{"SetMaxClaimBatchSize(0)", "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetMaxClaimBatchSize(cross(cur), 0) }},
		{"SetMaxClaimBatchSize(501)", "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetMaxClaimBatchSize(cross(cur), 501) }},
		{"SetSlotStep(interval 120s not allowed, step 60s)", "[GNOSWAP-ORDER-DCA-003]", func() { dca.SetSlotStep(cross(cur), 120, 60) }},
		{"SetSlotStep(interval 1 day, step 0)", "[GNOSWAP-ORDER-DCA-020]", func() { dca.SetSlotStep(cross(cur), h.Day, 0) }},
		{"SetSlotStep(interval 1 day, step -3600s)", "[GNOSWAP-ORDER-DCA-020]", func() { dca.SetSlotStep(cross(cur), h.Day, -h.Hour) }},
		{"SetSlotStep(interval 1 day, step 7h, not a divisor)", "[GNOSWAP-ORDER-DCA-020]", func() { dca.SetSlotStep(cross(cur), h.Day, 7*h.Hour) }},
		{"SetSlotStep(interval 1 day, step 2 days, above the interval)", "[GNOSWAP-ORDER-DCA-020]", func() { dca.SetSlotStep(cross(cur), h.Day, 2*h.Day) }},
		{"UpgradeImpl(impl/v9, unknown version)", "initializer not found", func() { dca.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/dca/impl/v9") }},
	}

	for _, b := range bad {
		h.Info(b.name + " by admin")
		h.Aborts(b.code, b.call)
		h.Eq(before, config())
	}

	h.Info("Config unchanged after every rejection")
	println()
}

func acceptBothBounds(cur realm) {
	println("[SCENARIO] 3. Both bounds are accepted")
	h.SetExecutionFeeRate(0, cur, 1000)
	h.SetExecutionFeeRate(0, cur, 0)
	h.SetMinExecutionGapRate(0, cur, 10_000)
	h.SetMinExecutionGapRate(0, cur, 0)
	h.SetMaxClaimBatchSize(0, cur, 500)
	h.SetMaxClaimBatchSize(0, cur, 1)

	dca.AddAllowedInterval(cross(cur), 365*h.Day)
	h.Info("AddAllowedInterval 31536000s (1 year) by admin")
	dca.AddAllowedInterval(cross(cur), 61)
	h.Info("AddAllowedInterval 61s by admin")
	dca.RemoveAllowedInterval(cross(cur), 61)
	h.Info("RemoveAllowedInterval 61s by admin")

	dca.SetSlotStep(cross(cur), h.Day, h.Day)
	h.Eq(h.Day, h.Config().SlotStep(h.Day))
	h.Info("SetSlotStep by admin")
	h.Detail("input", "interval 86400s, slot step 86400s")
	h.Detail("result", ufmt.Sprintf("slot step of 86400s is %ds", h.Config().SlotStep(h.Day)))

	dca.SetSlotStep(cross(cur), h.Day, 1)
	h.Eq(int64(1), h.Config().SlotStep(h.Day))
	h.Info("SetSlotStep by admin")
	h.Detail("input", "interval 86400s, slot step 1s")
	h.Detail("result", ufmt.Sprintf("slot step of 86400s is %ds", h.Config().SlotStep(h.Day)))

	dca.SetOrderLimits(cross(cur), 1, 10_000)
	h.Eq(int64(10_000), h.Config().MaxExecutionCount())
	h.Info("SetOrderLimits by admin")
	h.Detail("input", "minAmountPerExecution 1, maxExecutionCount 10000")

	printConfig("GetConfig after the bounds")
	println()
}

func applyOrderLimitsToNewOrders(cur realm) {
	println("[SCENARIO] 4. Order limits apply to new orders")
	dca.SetOrderLimits(cross(cur), 100, 3)
	h.Info("SetOrderLimits by admin")
	h.Detail("input", "minAmountPerExecution 100, maxExecutionCount 3")

	testing.SetRealm(h.User("alice"))
	h.Fund(0, cur, h.FooPath, 1000)

	h.Info("CreateOrder by alice: 99 FOO per round, 3 rounds (below the minimum amount)")
	h.Aborts("[GNOSWAP-ORDER-DCA-004] invalid amount || amountPerExecution(99) must be >= 100", func() {
		dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 99, 3)
	})
	h.Info("CreateOrder by alice: 100 FOO per round, 4 rounds (above the maximum count)")
	h.Aborts("[GNOSWAP-ORDER-DCA-005] invalid number of executions || executionCount(4) must be in [1, 3]", func() {
		dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 100, 4)
	})
	h.Info("CreateOrder by alice: 100 FOO per round, 0 rounds")
	h.Aborts("[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 100, 0) })
	h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 100, 3)
	println()
}

func config() string {
	c := h.Config()

	return ufmt.Sprintf("execution %d min %d max %d intervals %s gap %d batch %d slotStep(day) %d slotStep(week) %d",
		c.ExecutionFeeRate(), c.MinAmountPerExecution(), c.MaxExecutionCount(),
		h.JoinInt64s(c.AllowedIntervals()), c.MinExecutionGapRate(), c.MaxClaimBatchSize(), c.SlotStep(h.Day), c.SlotStep(7*h.Day))
}

// printConfig prints the stored config as an action block.
func printConfig(title string) {
	c := h.Config()

	h.Info(title)
	h.Detail("fee", ufmt.Sprintf("execution fee rate %d bps", c.ExecutionFeeRate()))
	h.Detail("limits", ufmt.Sprintf("min %d per round, max %d rounds", c.MinAmountPerExecution(), c.MaxExecutionCount()))
	h.Detail("interval", "allowed "+h.JoinInt64s(c.AllowedIntervals())+" seconds")
	h.Detail("gap", ufmt.Sprintf("min execution gap rate %d bps", c.MinExecutionGapRate()))
	h.Detail("batch", ufmt.Sprintf("max claim batch size %d", c.MaxClaimBatchSize()))
	h.Detail("slots", ufmt.Sprintf("slot step %ds for daily orders, %ds for weekly orders", c.SlotStep(h.Day), c.SlotStep(7*h.Day)))
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 0. Deployment defaults
// [INFO] GetConfig at deployment
//     fee     : execution fee rate 15 bps
//     limits  : min 1 per round, max 1000 rounds
//     interval: allowed [60 3600 86400 604800 2592000] seconds
//     gap     : min execution gap rate 5000 bps
//     batch   : max claim batch size 50
//     slots   : slot step 3600s for daily orders, 86400s for weekly orders
//
// [SCENARIO] 1. Non-admin callers are rejected by every admin entry point
// [INFO] SetExecutionFeeRate 1 bps by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] SetOrderLimits min 1, max 1 by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] AddAllowedInterval 120s by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] RemoveAllowedInterval 60s by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] SetMinExecutionGapRate 1 bps by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] SetMaxClaimBatchSize 1 by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] SetSlotStep interval 86400s, step 86400s by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] UpgradeImpl to impl/v0 by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] SetExecutionFeeRate -1 bps by keeper (not admin)
// [EXPECT] reverted with "unauthorized"
// [INFO] Config unchanged after every rejection
//
// [SCENARIO] 2. Out-of-bound values are rejected with their error code; the config is unchanged
// [INFO] SetExecutionFeeRate(-1) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-018] invalid execution fee rate"
// [INFO] SetExecutionFeeRate(1001) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-018] invalid execution fee rate"
// [INFO] SetOrderLimits(minAmountPerExecution 0, maxExecutionCount 10) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetOrderLimits(minAmountPerExecution 1, maxExecutionCount 0) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetOrderLimits(minAmountPerExecution 1, maxExecutionCount 10001) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] AddAllowedInterval(59s) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] AddAllowedInterval(1 year + 1s) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] AddAllowedInterval(3600s, already allowed) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] RemoveAllowedInterval(120s, not allowed) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] SetMinExecutionGapRate(-1) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetMinExecutionGapRate(10001) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetMaxClaimBatchSize(0) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetMaxClaimBatchSize(501) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetSlotStep(interval 120s not allowed, step 60s) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] SetSlotStep(interval 1 day, step 0) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-020]"
// [INFO] SetSlotStep(interval 1 day, step -3600s) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-020]"
// [INFO] SetSlotStep(interval 1 day, step 7h, not a divisor) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-020]"
// [INFO] SetSlotStep(interval 1 day, step 2 days, above the interval) by admin
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-020]"
// [INFO] UpgradeImpl(impl/v9, unknown version) by admin
// [EXPECT] reverted with "initializer not found"
// [INFO] Config unchanged after every rejection
//
// [SCENARIO] 3. Both bounds are accepted
// [INFO] SetExecutionFeeRate 1000 bps
// [INFO] SetExecutionFeeRate 0 bps
// [INFO] SetMinExecutionGapRate 10000 bps
// [INFO] SetMinExecutionGapRate 0 bps
// [INFO] SetMaxClaimBatchSize 500
// [INFO] SetMaxClaimBatchSize 1
// [INFO] AddAllowedInterval 31536000s (1 year) by admin
// [INFO] AddAllowedInterval 61s by admin
// [INFO] RemoveAllowedInterval 61s by admin
// [INFO] SetSlotStep by admin
//     input   : interval 86400s, slot step 86400s
//     result  : slot step of 86400s is 86400s
// [INFO] SetSlotStep by admin
//     input   : interval 86400s, slot step 1s
//     result  : slot step of 86400s is 1s
// [INFO] SetOrderLimits by admin
//     input   : minAmountPerExecution 1, maxExecutionCount 10000
// [INFO] GetConfig after the bounds
//     fee     : execution fee rate 0 bps
//     limits  : min 1 per round, max 10000 rounds
//     interval: allowed [60 3600 86400 604800 2592000 31536000] seconds
//     gap     : min execution gap rate 0 bps
//     batch   : max claim batch size 1
//     slots   : slot step 1s for daily orders, 86400s for weekly orders
//
// [SCENARIO] 4. Order limits apply to new orders
// [INFO] SetOrderLimits by admin
//     input   : minAmountPerExecution 100, maxExecutionCount 3
// [INFO] CreateOrder by alice: 99 FOO per round, 3 rounds (below the minimum amount)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004] invalid amount || amountPerExecution(99) must be >= 100"
// [INFO] CreateOrder by alice: 100 FOO per round, 4 rounds (above the maximum count)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-005] invalid number of executions || executionCount(4) must be in [1, 3]"
// [INFO] CreateOrder by alice: 100 FOO per round, 0 rounds
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-005]"
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 100 FOO per round, 3 rounds, execution fee 0 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 300 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 300 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//
// [SCENARIO] done
