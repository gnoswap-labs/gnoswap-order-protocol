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
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))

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
