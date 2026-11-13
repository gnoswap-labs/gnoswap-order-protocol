package impl

import (
	"chain"
	"math"
	"testing"

	"gno.land/p/gnoswap/order/access/manager/v0"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
)

var (
	testMalloryAddr = testutils.TestAddress("mallory")
	testFooPath     = "gno.land/r/onbloc/foo.FOO"
	testBarPath     = "gno.land/r/onbloc/bar.BAR"
)

// Crossing helpers: like the proxy, they make the realm set by
// testing.SetRealm visible to the implementation as rlm.Previous().

func setOrderLimits(cur realm, d *dcaOrderImpl, minAmountPerExecution int64, maxExecutionCount int64) {
	d.SetOrderLimits(0, cur, minAmountPerExecution, maxExecutionCount)
}

func setMinExecutionGapRate(cur realm, d *dcaOrderImpl, minExecutionGapRate int64) {
	d.SetMinExecutionGapRate(0, cur, minExecutionGapRate)
}

func setMaxPoolPriceDeviationRate(cur realm, d *dcaOrderImpl, maxPoolPriceDeviationRate int64) {
	d.SetMaxPoolPriceDeviationRate(0, cur, maxPoolPriceDeviationRate)
}

func setMaxPairPriceLimitAge(cur realm, d *dcaOrderImpl, maxPairPriceLimitAge int64) {
	d.SetMaxPairPriceLimitAge(0, cur, maxPairPriceLimitAge)
}

func setMaxClaimBatchSize(cur realm, d *dcaOrderImpl, maxClaimBatchSize int64) {
	d.SetMaxClaimBatchSize(0, cur, maxClaimBatchSize)
}

func addAllowedInterval(cur realm, d *dcaOrderImpl, interval int64) {
	d.AddAllowedInterval(0, cur, interval)
}

func removeAllowedInterval(cur realm, d *dcaOrderImpl, interval int64) {
	d.RemoveAllowedInterval(0, cur, interval)
}

func TestDefaultConfig(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		actual   func(cur realm) any
		expected any
	}{
		{name: "min amount per execution", actual: func(cur realm) any { return getTestConfig(cur).MinAmountPerExecution() }, expected: int64(1)},
		{name: "max execution count", actual: func(cur realm) any { return getTestConfig(cur).MaxExecutionCount() }, expected: int64(1_000)},
		{name: "max claim batch size", actual: func(cur realm) any { return getTestConfig(cur).MaxClaimBatchSize() }, expected: int64(50)},
		{name: "execution fee rate", actual: func(cur realm) any { return getTestConfig(cur).ExecutionFeeRate() }, expected: defaultExecutionFeeRate},
		{name: "execution fee rate is the router's default swap fee", actual: func(cur realm) any { return getTestConfig(cur).ExecutionFeeRate() }, expected: int64(15)},
		{name: "execution fee cap is the router's maximum swap fee", actual: func(cur realm) any { return pdca.MaxExecutionFeeRate }, expected: int64(1_000)},
		{name: "allowed interval count", actual: func(cur realm) any { return len(getTestConfig(cur).AllowedIntervals()) }, expected: 5},
		{name: "last allowed interval", actual: func(cur realm) any { return getTestConfig(cur).AllowedIntervals()[4] }, expected: intervalMonth},
		{name: "min execution gap rate", actual: func(cur realm) any { return getTestConfig(cur).MinExecutionGapRate() }, expected: int64(5_000)},
		{name: "minute slot step", actual: func(cur realm) any { return getTestConfig(cur).SlotStep(intervalMinute) }, expected: intervalMinute},
		{name: "hourly slot step", actual: func(cur realm) any { return getTestConfig(cur).SlotStep(intervalHour) }, expected: intervalHour},
		{name: "daily slot step", actual: func(cur realm) any { return getTestConfig(cur).SlotStep(intervalDay) }, expected: intervalHour},
		{name: "weekly slot step", actual: func(cur realm) any { return getTestConfig(cur).SlotStep(intervalWeek) }, expected: intervalDay},
		{name: "monthly slot step", actual: func(cur realm) any { return getTestConfig(cur).SlotStep(intervalMonth) }, expected: intervalDay},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(cur))
		})
	}
}

func TestGetConfigReturnsCopy(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)

	config := d.GetConfig()
	config.SetMaxClaimBatchSize(1)
	config.SetExecutionFeeRate(1)
	config.SetMinExecutionGapRate(1)

	stored := d.store.GetConfig()
	uassert.Equal(t, defaultMaxClaimBatchSize, stored.MaxClaimBatchSize())
	uassert.Equal(t, defaultExecutionFeeRate, stored.ExecutionFeeRate())
	uassert.Equal(t, defaultMinExecutionGapRate, stored.MinExecutionGapRate())
}

func getTestConfig(cur realm) *pdca.Config {
	config := newTestDCAOrder(cur).GetConfig()

	return config
}

func TestSetOrderLimits(cur realm, t *testing.T) {
	tests := []struct {
		name                  string
		caller                address
		minAmountPerExecution int64
		maxExecutionCount     int64
		expectedError         string
	}{
		{name: "admin sets the limits", caller: testAdminAddr, minAmountPerExecution: 10, maxExecutionCount: 100},
		{name: "admin sets the limit", caller: testAdminAddr, minAmountPerExecution: 1, maxExecutionCount: maxExecutionCountLimit},
		{name: "non-admin", caller: testMalloryAddr, minAmountPerExecution: 10, maxExecutionCount: 100, expectedError: "unauthorized"},
		{name: "zero min amount", caller: testAdminAddr, minAmountPerExecution: 0, maxExecutionCount: 100, expectedError: errInvalidConfig},
		{name: "zero max execution count", caller: testAdminAddr, minAmountPerExecution: 1, maxExecutionCount: 0, expectedError: errInvalidConfig},
		{name: "above the limit", caller: testAdminAddr, minAmountPerExecution: 1, maxExecutionCount: maxExecutionCountLimit + 1, expectedError: errInvalidConfig},
		{name: "10,000 rounds is the limit", caller: testAdminAddr, minAmountPerExecution: 1, maxExecutionCount: 10_000},
		{name: "10,001 rounds is rejected", caller: testAdminAddr, minAmountPerExecution: 1, maxExecutionCount: 10_001, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setOrderLimits(cross(cur), d, tt.minAmountPerExecution, tt.maxExecutionCount)
				})

				return
			}

			setOrderLimits(cross(cur), d, tt.minAmountPerExecution, tt.maxExecutionCount)
			uassert.Equal(t, tt.minAmountPerExecution, d.store.GetConfig().MinAmountPerExecution())
			uassert.Equal(t, tt.maxExecutionCount, d.store.GetConfig().MaxExecutionCount())
		})
	}
}

func TestSetMinExecutionGapRate(cur realm, t *testing.T) {
	tests := []struct {
		name                string
		caller              address
		minExecutionGapRate int64
		expectedError       string
	}{
		{name: "admin sets the gap", caller: testAdminAddr, minExecutionGapRate: 2_500},
		{name: "no gap", caller: testAdminAddr, minExecutionGapRate: 0},
		{name: "full interval", caller: testAdminAddr, minExecutionGapRate: 10_000},
		{name: "non-admin", caller: testMalloryAddr, minExecutionGapRate: 2_500, expectedError: "unauthorized"},
		{name: "negative", caller: testAdminAddr, minExecutionGapRate: -1, expectedError: errInvalidConfig},
		{name: "above a full interval", caller: testAdminAddr, minExecutionGapRate: 10_001, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setMinExecutionGapRate(cross(cur), d, tt.minExecutionGapRate)
				})

				return
			}

			setMinExecutionGapRate(cross(cur), d, tt.minExecutionGapRate)
			uassert.Equal(t, tt.minExecutionGapRate, d.store.GetConfig().MinExecutionGapRate())
		})
	}
}

func TestSetMaxPoolPriceDeviationRate(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		rate          int64
		expectedError string
	}{
		{name: "admin sets the rate", caller: testAdminAddr, rate: 1_500},
		{name: "zero disables the check", caller: testAdminAddr, rate: 0},
		{name: "full price", caller: testAdminAddr, rate: 10_000},
		{name: "non-admin", caller: testMalloryAddr, rate: 1_500, expectedError: "unauthorized"},
		{name: "negative", caller: testAdminAddr, rate: -1, expectedError: errInvalidConfig},
		{name: "above a full price", caller: testAdminAddr, rate: 10_001, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrderWithoutWhitelist(cur)
			uassert.Equal(t, defaultMaxPoolPriceDeviationRate, d.store.GetConfig().MaxPoolPriceDeviationRate())

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setMaxPoolPriceDeviationRate(cross(cur), d, tt.rate)
				})
				uassert.Equal(t, defaultMaxPoolPriceDeviationRate, d.store.GetConfig().MaxPoolPriceDeviationRate())

				return
			}

			setMaxPoolPriceDeviationRate(cross(cur), d, tt.rate)
			uassert.Equal(t, tt.rate, d.store.GetConfig().MaxPoolPriceDeviationRate())
		})
	}
}

func TestSetMaxPairPriceLimitAge(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		age           int64
		expectedError string
	}{
		{name: "admin sets the age", caller: testAdminAddr, age: 600},
		{name: "one minute", caller: testAdminAddr, age: minMaxPairPriceLimitAge},
		{name: "seven days", caller: testAdminAddr, age: maxMaxPairPriceLimitAge},
		{name: "non-admin", caller: testMalloryAddr, age: 600, expectedError: "unauthorized"},
		{name: "zero cannot disable the check", caller: testAdminAddr, age: 0, expectedError: errInvalidConfig},
		{name: "negative", caller: testAdminAddr, age: -1, expectedError: errInvalidConfig},
		{name: "below one minute", caller: testAdminAddr, age: minMaxPairPriceLimitAge - 1, expectedError: errInvalidConfig},
		{name: "above seven days", caller: testAdminAddr, age: maxMaxPairPriceLimitAge + 1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrderWithoutWhitelist(cur)
			uassert.Equal(t, defaultMaxPairPriceLimitAge, d.store.GetConfig().MaxPairPriceLimitAge())

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setMaxPairPriceLimitAge(cross(cur), d, tt.age)
				})
				uassert.Equal(t, defaultMaxPairPriceLimitAge, d.store.GetConfig().MaxPairPriceLimitAge())

				return
			}

			setMaxPairPriceLimitAge(cross(cur), d, tt.age)
			uassert.Equal(t, tt.age, d.store.GetConfig().MaxPairPriceLimitAge())
		})
	}
}

func TestSetMaxClaimBatchSize(cur realm, t *testing.T) {
	tests := []struct {
		name              string
		caller            address
		maxClaimBatchSize int64
		expectedError     string
	}{
		{name: "admin sets the batch", caller: testAdminAddr, maxClaimBatchSize: 10},
		{name: "admin sets the limit", caller: testAdminAddr, maxClaimBatchSize: maxClaimBatchSizeLimit},
		{name: "non-admin", caller: testMalloryAddr, maxClaimBatchSize: 10, expectedError: "unauthorized"},
		{name: "zero", caller: testAdminAddr, maxClaimBatchSize: 0, expectedError: errInvalidConfig},
		{name: "negative", caller: testAdminAddr, maxClaimBatchSize: -1, expectedError: errInvalidConfig},
		{name: "above the limit", caller: testAdminAddr, maxClaimBatchSize: maxClaimBatchSizeLimit + 1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setMaxClaimBatchSize(cross(cur), d, tt.maxClaimBatchSize)
				})

				return
			}

			setMaxClaimBatchSize(cross(cur), d, tt.maxClaimBatchSize)
			uassert.Equal(t, tt.maxClaimBatchSize, d.store.GetConfig().MaxClaimBatchSize())
		})
	}
}

func TestAddAllowedInterval(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		interval      int64
		expected      []int64
		expectedError string
	}{
		{
			name:     "inserted in ascending order",
			caller:   testAdminAddr,
			interval: 120,
			expected: []int64{60, 120, 3600, 86400, 604800, 2592000},
		},
		{
			name:     "max bound",
			caller:   testAdminAddr,
			interval: maxAllowedInterval,
			expected: []int64{60, 3600, 86400, 604800, 2592000, 31536000},
		},
		{name: "non-admin", caller: testMalloryAddr, interval: 120, expectedError: "unauthorized"},
		{name: "zero", caller: testAdminAddr, interval: 0, expectedError: errInvalidInterval},
		{name: "below the min bound", caller: testAdminAddr, interval: minAllowedInterval - 1, expectedError: errInvalidInterval},
		{name: "above the max bound", caller: testAdminAddr, interval: maxAllowedInterval + 1, expectedError: errInvalidInterval},
		{name: "already allowed", caller: testAdminAddr, interval: intervalHour, expectedError: errInvalidInterval},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					addAllowedInterval(cross(cur), d, tt.interval)
				})

				return
			}

			addAllowedInterval(cross(cur), d, tt.interval)
			uassert.True(t, d.store.GetConfig().IsAllowedInterval(tt.interval))
			assertAllowedIntervals(t, tt.expected, d.store.GetConfig().AllowedIntervals())
		})
	}
}

func TestRemoveAllowedInterval(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		remaining     []int64 // allowed intervals before the call
		interval      int64
		expectedError string
	}{
		{name: "removes an interval", caller: testAdminAddr, remaining: defaultAllowedIntervals(), interval: intervalMinute},
		{name: "non-admin", caller: testMalloryAddr, remaining: defaultAllowedIntervals(), interval: intervalMinute, expectedError: "unauthorized"},
		{name: "not allowed", caller: testAdminAddr, remaining: defaultAllowedIntervals(), interval: 120, expectedError: errInvalidInterval},
		{name: "last allowed interval", caller: testAdminAddr, remaining: []int64{intervalDay}, interval: intervalDay, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			config := d.store.GetConfig()
			for _, interval := range config.AllowedIntervals() {
				if !containsInterval(tt.remaining, interval) {
					config.RemoveAllowedInterval(interval)
				}
			}

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					removeAllowedInterval(cross(cur), d, tt.interval)
				})

				return
			}

			removeAllowedInterval(cross(cur), d, tt.interval)
			uassert.False(t, config.IsAllowedInterval(tt.interval))
			uassert.Equal(t, len(tt.remaining)-1, len(config.AllowedIntervals()))
		})
	}
}

func assertAllowedIntervals(t *testing.T, expected []int64, actual []int64) {
	t.Helper()

	uassert.Equal(t, len(expected), len(actual))

	for i := range expected {
		uassert.Equal(t, expected[i], actual[i])
	}
}

func containsInterval(intervals []int64, interval int64) bool {
	for _, v := range intervals {
		if v == interval {
			return true
		}
	}

	return false
}

func TestAdminCallsRejectedWhileExecuting(cur realm, t *testing.T) {
	tests := []struct {
		name string
		call func(d *dcaOrderImpl, rlm realm)
	}{
		{name: "execution fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, 30) }},
		{name: "order limits", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 10, 100) }},
		{name: "min execution gap rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetMinExecutionGapRate(0, rlm, 2_500) }},
		{name: "claim batch size", call: func(d *dcaOrderImpl, rlm realm) { d.SetMaxClaimBatchSize(0, rlm, 10) }},
		{name: "add interval", call: func(d *dcaOrderImpl, rlm realm) { d.AddAllowedInterval(0, rlm, 120) }},
		{name: "remove interval", call: func(d *dcaOrderImpl, rlm realm) { d.RemoveAllowedInterval(0, rlm, 60) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.SetExecuting(0, cur, true)

			// The lock is checked before the caller is authorized.
			uassert.PanicsContains(t, cur, errReentrant, func() {
				tt.call(d, cur)
			})
		})
	}
}

func TestAssertIsAuthorizedKeeper(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		public        bool // ExecuteGroup reassigned to PublicRole
		granted       bool // testKeeperAddr holds DCAKeeperRole
		closed        bool // the DCA target is closed
		expectedPanic bool
	}{
		{name: "not a keeper at deployment", expectedPanic: true},
		{name: "keeper at deployment", granted: true, expectedPanic: false},
		{name: "public once reassigned", public: true, expectedPanic: false},
		{name: "closed target", granted: true, closed: true, expectedPanic: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			// Start from the deployment wiring: other tests make rounds public.
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))
			keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)

			if tt.public {
				keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
			}

			if tt.granted {
				keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, testKeeperAddr)
			}

			if tt.closed {
				keeper.SetTargetClosed(cross(cur), keeper.DCATarget, true)
			}

			if tt.expectedPanic {
				uassert.PanicsContains(t, cur, errNotKeeper, func() {
					assertIsAuthorizedKeeper(keeper.DCATarget, testKeeperAddr)
				})
			} else {
				uassert.NotPanics(t, cur, func() {
					assertIsAuthorizedKeeper(keeper.DCATarget, testKeeperAddr)
				})
			}

			// Restore the deployment wiring for the next case.
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))
			keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
			keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, testKeeperAddr)
			keeper.SetTargetClosed(cross(cur), keeper.DCATarget, false)
		})
	}
}

func TestAssertIsNotHalted(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		target        string
		halted        []string
		operations    []string
		expectedPanic string
	}{
		{name: "nothing halted", operations: []string{halt.OperationExecute, halt.OperationWithdraw}},
		{
			name:       "other operation halted",
			target:     halt.TargetDCA,
			halted:     []string{halt.OperationExecute},
			operations: []string{halt.OperationWithdraw},
		},
		{
			name:       "another target halted",
			target:     halt.TargetLimit,
			halted:     []string{halt.OperationExecute},
			operations: []string{halt.OperationExecute},
		},
		{
			name:          "checked operation halted for DCA",
			target:        halt.TargetDCA,
			halted:        []string{halt.OperationExecute},
			operations:    []string{halt.OperationExecute},
			expectedPanic: "operation(execute)",
		},
		{
			name:          "checked operation halted for every target",
			target:        halt.TargetAll,
			halted:        []string{halt.OperationWithdraw},
			operations:    []string{halt.OperationWithdraw},
			expectedPanic: "operation(withdraw)",
		},
		{
			name:          "any checked operation halted",
			target:        halt.TargetDCA,
			halted:        []string{halt.OperationWithdraw},
			operations:    []string{halt.OperationExecute, halt.OperationWithdraw},
			expectedPanic: "operation(withdraw)",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))

			for _, operation := range tt.halted {
				halt.SetHalted(cross(cur), tt.target, operation, true)
			}

			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, func() {
					assertIsNotHalted(tt.operations...)
				})
			} else {
				uassert.NotPanics(t, cur, func() {
					assertIsNotHalted(tt.operations...)
				})
			}

			for _, operation := range tt.halted {
				halt.SetHalted(cross(cur), tt.target, operation, false)
			}
		})
	}
}

func TestHaltedOperation(cur realm, t *testing.T) {
	tests := []struct {
		name              string
		target            string
		halted            []string
		operations        []string
		expectedOperation string
		expectedHalted    bool
	}{
		{name: "no operations checked", target: halt.TargetDCA, halted: []string{halt.OperationExecute}},
		{name: "nothing halted", operations: []string{halt.OperationExecute, halt.OperationWithdraw}},
		{name: "another target halted", target: halt.TargetLimit, halted: []string{halt.OperationExecute}, operations: executionHaltOperations},
		{name: "unchecked operation halted", target: halt.TargetDCA, halted: []string{halt.OperationExecute}, operations: []string{halt.OperationWithdraw}},
		{
			name:              "execute halted is reported",
			target:            halt.TargetDCA,
			halted:            []string{halt.OperationExecute},
			operations:        executionHaltOperations,
			expectedOperation: halt.OperationExecute,
			expectedHalted:    true,
		},
		{
			name:              "withdraw halted is reported",
			target:            halt.TargetAll,
			halted:            []string{halt.OperationWithdraw},
			operations:        executionHaltOperations,
			expectedOperation: halt.OperationWithdraw,
			expectedHalted:    true,
		},
		{
			name:              "first halted operation is returned",
			target:            halt.TargetDCA,
			halted:            []string{halt.OperationExecute, halt.OperationWithdraw},
			operations:        []string{halt.OperationWithdraw, halt.OperationExecute},
			expectedOperation: halt.OperationWithdraw,
			expectedHalted:    true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))

			for _, operation := range tt.halted {
				halt.SetHalted(cross(cur), tt.target, operation, true)
			}

			operation, halted := haltedOperation(tt.operations...)
			uassert.Equal(t, tt.expectedOperation, operation)
			uassert.Equal(t, tt.expectedHalted, halted)

			for _, operation := range tt.halted {
				halt.SetHalted(cross(cur), tt.target, operation, false)
			}
		})
	}
}

func TestSetSlotStep(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		interval      int64
		slotStep      int64
		expectedStep  int64
		expectedError string
	}{
		{name: "finer daily slots", caller: testAdminAddr, interval: intervalDay, slotStep: 30 * intervalMinute, expectedStep: 30 * intervalMinute},
		{name: "single daily slot", caller: testAdminAddr, interval: intervalDay, slotStep: intervalDay, expectedStep: intervalDay},
		{name: "split a single-slot interval", caller: testAdminAddr, interval: intervalHour, slotStep: 15 * intervalMinute, expectedStep: 15 * intervalMinute},
		{name: "not admin or governance", caller: testAliceAddr, interval: intervalDay, slotStep: 30 * intervalMinute, expectedStep: intervalHour, expectedError: "unauthorized"},
		{name: "interval not allowed", caller: testAdminAddr, interval: 120, slotStep: intervalMinute, expectedStep: 0, expectedError: errInvalidInterval},
		{name: "step not dividing the interval", caller: testAdminAddr, interval: intervalDay, slotStep: 7 * intervalHour, expectedStep: intervalHour, expectedError: errInvalidSlotStep},
		{name: "step longer than the interval", caller: testAdminAddr, interval: intervalDay, slotStep: 2 * intervalDay, expectedStep: intervalHour, expectedError: errInvalidSlotStep},
		{name: "zero step", caller: testAdminAddr, interval: intervalDay, slotStep: 0, expectedStep: intervalHour, expectedError: errInvalidSlotStep},
		{name: "negative step", caller: testAdminAddr, interval: intervalDay, slotStep: -intervalHour, expectedStep: intervalHour, expectedError: errInvalidSlotStep},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			call := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) { d.SetSlotStep(0, rlm, tt.interval, tt.slotStep) })
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, call)
			} else {
				call()
			}

			uassert.Equal(t, tt.expectedStep, d.store.GetConfig().SlotStep(tt.interval))
		})
	}
}

func TestSlotStepAppliesToNewOrdersOnly(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		slotStep      int64
		slotOffset    int64
		expectedError string
	}{
		{name: "finer step opens a half-hour slot", slotStep: 30 * intervalMinute, slotOffset: 9*intervalHour + 30*intervalMinute},
		{name: "coarser step closes an hourly slot", slotStep: 12 * intervalHour, slotOffset: 9 * intervalHour, expectedError: errInvalidSlotOffset},
		{name: "coarser step keeps its own slots", slotStep: 12 * intervalHour, slotOffset: 12 * intervalHour},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.SetSlotStep(0, rlm, intervalDay, tt.slotStep) })
			fund(cur, testAliceAddr, 1000)

			create := func() {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) {
					d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalDay, tt.slotOffset, 1000, 1)
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, create)
				return
			}

			create()

			groupID := pdca.MakeGroupID(testFooPath, testBarPath, intervalDay, tt.slotOffset)
			uassert.Equal(t, tt.slotOffset, mustGroup(d, groupID).NextExecutionTimestamp()%intervalDay)
		})
	}
}

var testGovernanceAddr, _ = access.GetAddress(prbac.ROLE_GOVERNANCE.String())

// adminSetter is one admin entry point with a valid argument,

// and how to read the value it sets.

type adminSetter struct {
	name string
	call func(d *dcaOrderImpl, rlm realm)
	get  func(c *pdca.Config) int64
	want int64
}

func adminSetters() []adminSetter {
	return []adminSetter{
		{name: "execution fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, 30) }, get: (*pdca.Config).ExecutionFeeRate, want: 30},
		{name: "min amount per execution", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 7, 70) }, get: (*pdca.Config).MinAmountPerExecution, want: 7},
		{name: "max execution count", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 7, 70) }, get: (*pdca.Config).MaxExecutionCount, want: 70},
		{name: "min execution gap rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetMinExecutionGapRate(0, rlm, 1_234) }, get: (*pdca.Config).MinExecutionGapRate, want: 1_234},
		{name: "max claim batch size", call: func(d *dcaOrderImpl, rlm realm) { d.SetMaxClaimBatchSize(0, rlm, 9) }, get: (*pdca.Config).MaxClaimBatchSize, want: 9},
		{
			name: "slot step",
			call: func(d *dcaOrderImpl, rlm realm) { d.SetSlotStep(0, rlm, intervalDay, 30*intervalMinute) },
			get:  func(c *pdca.Config) int64 { return c.SlotStep(intervalDay) },
			want: 30 * intervalMinute,
		},
		{
			name: "allowed interval count after adding",
			call: func(d *dcaOrderImpl, rlm realm) { d.AddAllowedInterval(0, rlm, 120) },
			get:  func(c *pdca.Config) int64 { return int64(len(c.AllowedIntervals())) },
			want: 6,
		},
		{
			name: "allowed interval count after removing",
			call: func(d *dcaOrderImpl, rlm realm) { d.RemoveAllowedInterval(0, rlm, intervalMinute) },
			get:  func(c *pdca.Config) int64 { return int64(len(c.AllowedIntervals())) },
			want: 4,
		},
	}
}

func TestAdminSettersAuthorization(cur realm, t *testing.T) {
	uassert.True(t, testGovernanceAddr.IsValid(), "the governance role must be set")
	uassert.NotEqual(t, testAdminAddr, testGovernanceAddr)

	callers := []struct {
		name       string
		caller     address
		authorized bool
	}{
		{name: "admin", caller: testAdminAddr, authorized: true},
		{name: "governance", caller: testGovernanceAddr, authorized: true},
		{name: "user", caller: testMalloryAddr, authorized: false},
		{name: "keeper", caller: testKeeperAddr, authorized: false},
	}

	for _, setter := range adminSetters() {
		for _, c := range callers {
			t.Run(setter.name+" by "+c.name, func(cur realm, t *testing.T) {
				d := newTestDCAOrder(cur)
				before := setter.get(d.store.GetConfig())

				// Capture only the call: callAs hands it to the proxy route,
				// and the setter's get is a method value it must not hold.
				setterCall := setter.call
				call := func() {
					callAs(cur, c.caller, func(_ int, rlm realm) { setterCall(d, rlm) })
				}

				if !c.authorized {
					uassert.AbortsContains(t, cur, "unauthorized", call)
					uassert.Equal(t, before, setter.get(d.store.GetConfig()))

					return
				}

				call()
				uassert.Equal(t, setter.want, setter.get(d.store.GetConfig()))
			})
		}
	}
}

func TestAdminSettersRejectInvalidValues(cur realm, t *testing.T) {
	// A rejected value leaves the setting as it was.
	tests := []struct {
		name          string
		call          func(d *dcaOrderImpl, rlm realm)
		get           func(c *pdca.Config) int64
		expectedError string
	}{
		{name: "negative min amount", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, -1, 100) }, get: (*pdca.Config).MinAmountPerExecution, expectedError: errInvalidConfig},
		{name: "negative max execution count", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 1, -1) }, get: (*pdca.Config).MaxExecutionCount, expectedError: errInvalidConfig},
		{name: "valid min amount kept when the count is invalid", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 5, 0) }, get: (*pdca.Config).MinAmountPerExecution, expectedError: errInvalidConfig},
		{name: "gap at the largest int64", call: func(d *dcaOrderImpl, rlm realm) { d.SetMinExecutionGapRate(0, rlm, math.MaxInt64) }, get: (*pdca.Config).MinExecutionGapRate, expectedError: errInvalidConfig},
		{name: "claim batch at the largest int64", call: func(d *dcaOrderImpl, rlm realm) { d.SetMaxClaimBatchSize(0, rlm, math.MaxInt64) }, get: (*pdca.Config).MaxClaimBatchSize, expectedError: errInvalidConfig},
		{name: "negative interval", call: func(d *dcaOrderImpl, rlm realm) { d.AddAllowedInterval(0, rlm, -intervalHour) }, get: func(c *pdca.Config) int64 { return int64(len(c.AllowedIntervals())) }, expectedError: errInvalidInterval},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			before := tt.get(d.store.GetConfig())

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testAdminAddr, func(_ int, rlm realm) { tt.call(d, rlm) })
			})
			uassert.Equal(t, before, tt.get(d.store.GetConfig()))
		})
	}
}

func TestAssertIsAdminCall(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		spoofed       bool
		nativeCoin    bool
		executing     bool
		expectedError string
	}{
		{name: "admin", caller: testAdminAddr},
		{name: "governance", caller: testGovernanceAddr},
		{name: "unauthorized caller", caller: testMalloryAddr, expectedError: "unauthorized"},
		{name: "spoofed realm", caller: testAdminAddr, spoofed: true, expectedError: "rlm does not match the current crossing frame"},
		{name: "native coin sent", caller: testAdminAddr, nativeCoin: true, expectedError: "[GNOSWAP-COMMON-002]"},
		{name: "during a group execution", caller: testAdminAddr, executing: true, expectedError: errReentrant},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.SetExecuting(0, cur, tt.executing)

			if tt.nativeCoin {
				testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1)})
				defer testing.SetOriginSend(nil)
			}

			prevAddr := address("")
			call := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) {
					if tt.spoofed {
						rlm = rlm.Previous() // not the current crossing frame
					}

					prevAddr = d.assertIsAdminCall(0, rlm).Address()
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, call)
				return
			}

			call()
			uassert.Equal(t, tt.caller, prevAddr)
		})
	}
}

func TestAddAllowedIntervalStartsWithOneSlot(cur realm, t *testing.T) {
	tests := []struct {
		name         string
		interval     int64
		expectedStep int64
	}{
		{name: "new two-minute interval", interval: 120, expectedStep: 120},
		{name: "smallest allowed interval", interval: minAllowedInterval + 60, expectedStep: minAllowedInterval + 60},
		{name: "largest allowed interval", interval: maxAllowedInterval, expectedStep: maxAllowedInterval},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.AddAllowedInterval(0, rlm, tt.interval) })

			config := d.store.GetConfig()
			uassert.Equal(t, tt.expectedStep, config.SlotStep(tt.interval))
			uassert.True(t, config.IsAllowedSlot(tt.interval, 0))
			uassert.False(t, config.IsAllowedSlot(tt.interval, 60))
			// Other intervals keep their steps.
			uassert.Equal(t, intervalHour, config.SlotStep(intervalDay))
			uassert.Equal(t, intervalDay, config.SlotStep(intervalWeek))
		})
	}
}

func TestRemoveAllowedIntervalDropsItsSlotStep(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)

	callAs(cur, testAdminAddr, func(_ int, rlm realm) {
		d.SetSlotStep(0, rlm, intervalDay, 30*intervalMinute)
	})
	callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.RemoveAllowedInterval(0, rlm, intervalDay) })

	config := d.store.GetConfig()
	uassert.Equal(t, int64(0), config.SlotStep(intervalDay))
	uassert.Equal(t, intervalDay, config.SlotStep(intervalWeek), "the next interval keeps its own step")
	uassert.Equal(t, intervalHour, config.SlotStep(intervalHour), "the previous interval keeps its own step")

	// Re-adding starts from a single slot, not the removed step.
	callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.AddAllowedInterval(0, rlm, intervalDay) })
	uassert.Equal(t, intervalDay, d.store.GetConfig().SlotStep(intervalDay))
}

func TestRemoveAllowedIntervalOfTheLastOne(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		interval      int64
		expectedError string
	}{
		{name: "the last allowed interval", interval: intervalDay, expectedError: errInvalidConfig},
		{name: "another interval when one remains", interval: intervalHour, expectedError: errInvalidInterval},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			config := d.store.GetConfig()
			for _, interval := range config.AllowedIntervals() {
				if interval != intervalDay {
					config.RemoveAllowedInterval(interval)
				}
			}

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.RemoveAllowedInterval(0, rlm, tt.interval) })
			})
			assertAllowedIntervals(t, []int64{intervalDay}, d.store.GetConfig().AllowedIntervals())
		})
	}
}

func TestRemovedIntervalKeepsItsGroupRunning(cur realm, t *testing.T) {
	ensureStack(cur)

	d := newTestDCAOrder(cur)
	createFundedOrder(cur, d, testAliceAddr, 1000, 2)

	callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.RemoveAllowedInterval(0, rlm, intervalMinute) })

	// New orders are rejected; the existing group still executes.
	fund(cur, testBobAddr, 1000)
	uassert.AbortsContains(t, cur, errInvalidInterval, func() {
		callAs(cur, testBobAddr, func(_ int, rlm realm) {
			d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1000, 1)
		})
	})

	for round := 1; round <= 2; round++ {
		executedAmountIn, _ := executeDue(cur, d, testGroupID)
		uassert.Equal(t, int64(1000), executedAmountIn)
	}

	uassert.Equal(t, int64(0), mustGroup(d, testGroupID).OrderAmount())
}

// createFundedOrderNoFund creates a FOO->BAR minute order of owner,

// who must already hold and approve the deposit.

func createFundedOrderNoFund(cur realm, d *dcaOrderImpl, owner address, amountPerExecution int64, executionCount int64) uint64 {
	orderID := uint64(0)

	callAs(cur, owner, func(_ int, rlm realm) {
		orderID = d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, amountPerExecution, executionCount)
	})

	return orderID
}
