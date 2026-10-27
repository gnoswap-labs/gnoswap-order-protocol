package impl

import (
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
	testAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	testMalloryAddr = testutils.TestAddress("mallory")
	testKeeperAddr  = testutils.TestAddress("keeper")
	testFooPath     = "gno.land/r/onbloc/foo.FOO"
	testBarPath     = "gno.land/r/onbloc/bar.BAR"
)

// Crossing helpers: like the proxy, they make the realm set by
// testing.SetRealm visible to the implementation as rlm.Previous().

func setCreationFeeRate(cur realm, d *dcaOrderImpl, creationFeeRate int64) {
	d.SetCreationFeeRate(0, cur, creationFeeRate)
}

func setExecutionFeeRate(cur realm, d *dcaOrderImpl, executionFeeRate int64) {
	d.SetExecutionFeeRate(0, cur, executionFeeRate)
}

func setOrderLimits(cur realm, d *dcaOrderImpl, minAmountPerExecution int64, maxExecutionCount int64) {
	d.SetOrderLimits(0, cur, minAmountPerExecution, maxExecutionCount)
}

func setPriceGuard(cur realm, d *dcaOrderImpl, twapWindowSeconds int64, maxTwapTickDeviation int64) {
	d.SetPriceGuard(0, cur, twapWindowSeconds, maxTwapTickDeviation)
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

func withdrawCreationFee(cur realm, d *dcaOrderImpl, tokenPath string, recipient address, amount int64) {
	d.WithdrawCreationFee(0, cur, tokenPath, recipient, amount)
}

func TestDefaultConfig(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		actual   func(cur realm) any
		expected any
	}{
		{name: "min amount per execution", actual: func(cur realm) any { return getTestConfig(cur).MinAmountPerExecution() }, expected: int64(1)},
		{name: "max execution count", actual: func(cur realm) any { return getTestConfig(cur).MaxExecutionCount() }, expected: int64(10_000)},
		{name: "max claim batch size", actual: func(cur realm) any { return getTestConfig(cur).MaxClaimBatchSize() }, expected: int64(50)},
		{name: "protocol fee rate", actual: func(cur realm) any { return getTestConfig(cur).ProtocolFeeRate() }, expected: defaultProtocolFeeRate},
		{name: "allowed interval count", actual: func(cur realm) any { return len(getTestConfig(cur).AllowedIntervals()) }, expected: 5},
		{name: "last allowed interval", actual: func(cur realm) any { return getTestConfig(cur).AllowedIntervals()[4] }, expected: intervalMonth},
		{name: "creation fee rate", actual: func(cur realm) any { return getTestConfig(cur).CreationFeeRate() }, expected: int64(0)},
		{name: "execution fee rate", actual: func(cur realm) any { return getTestConfig(cur).ExecutionFeeRate() }, expected: int64(0)},
		{name: "twap window seconds", actual: func(cur realm) any { return getTestConfig(cur).TwapWindowSeconds() }, expected: int64(300)},
		{name: "max twap tick deviation", actual: func(cur realm) any { return getTestConfig(cur).MaxTwapTickDeviation() }, expected: int64(200)},
		{name: "min execution gap rate", actual: func(cur realm) any { return getTestConfig(cur).MinExecutionGapRate() }, expected: int64(5_000)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(cur))
		})
	}
}

func TestGetConfigReturnsCopy(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)

	config, err := d.GetConfig()
	uassert.NoError(t, err)
	config.SetMaxClaimBatchSize(1)
	config.SetProtocolFeeRate(1)
	config.SetCreationFeeRate(1)
	config.SetExecutionFeeRate(1)
	config.SetTwapWindowSeconds(1)
	config.SetMaxTwapTickDeviation(1)
	config.SetMinExecutionGapRate(1)

	stored := d.store.GetConfig()
	uassert.Equal(t, defaultMaxClaimBatchSize, stored.MaxClaimBatchSize())
	uassert.Equal(t, defaultProtocolFeeRate, stored.ProtocolFeeRate())
	uassert.Equal(t, defaultCreationFeeRate, stored.CreationFeeRate())
	uassert.Equal(t, defaultExecutionFeeRate, stored.ExecutionFeeRate())
	uassert.Equal(t, defaultTwapWindowSeconds, stored.TwapWindowSeconds())
	uassert.Equal(t, defaultMaxTwapTickDeviation, stored.MaxTwapTickDeviation())
	uassert.Equal(t, defaultMinExecutionGapRate, stored.MinExecutionGapRate())
}

func getTestConfig(cur realm) *pdca.Config {
	config, err := newTestDCAOrder(cur).GetConfig()
	if err != nil {
		panic(err)
	}

	return config
}

func TestSetCreationFeeRate(cur realm, t *testing.T) {
	tests := []struct {
		name            string
		caller          address
		creationFeeRate int64
		expectedError   string
	}{
		{name: "admin sets the fee", caller: testAdminAddr, creationFeeRate: 30},
		{name: "admin sets the max fee", caller: testAdminAddr, creationFeeRate: maxCreationFeeRate},
		{name: "non-admin", caller: testMalloryAddr, creationFeeRate: 30, expectedError: "unauthorized"},
		{name: "above the max", caller: testAdminAddr, creationFeeRate: maxCreationFeeRate + 1, expectedError: errInvalidConfig},
		{name: "negative", caller: testAdminAddr, creationFeeRate: -1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setCreationFeeRate(cross(cur), d, tt.creationFeeRate)
				})
				return
			}

			setCreationFeeRate(cross(cur), d, tt.creationFeeRate)
			uassert.Equal(t, tt.creationFeeRate, d.store.GetConfig().CreationFeeRate())
		})
	}
}

func TestSetExecutionFeeRate(cur realm, t *testing.T) {
	tests := []struct {
		name             string
		caller           address
		executionFeeRate int64
		expectedError    string
	}{
		{name: "admin sets the fee", caller: testAdminAddr, executionFeeRate: 10},
		{name: "admin sets the max fee", caller: testAdminAddr, executionFeeRate: maxExecutionFeeRate},
		{name: "non-admin", caller: testMalloryAddr, executionFeeRate: 10, expectedError: "unauthorized"},
		{name: "above the max", caller: testAdminAddr, executionFeeRate: maxExecutionFeeRate + 1, expectedError: errInvalidConfig},
		{name: "negative", caller: testAdminAddr, executionFeeRate: -1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setExecutionFeeRate(cross(cur), d, tt.executionFeeRate)
				})
				return
			}

			setExecutionFeeRate(cross(cur), d, tt.executionFeeRate)
			uassert.Equal(t, tt.executionFeeRate, d.store.GetConfig().ExecutionFeeRate())
		})
	}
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

func TestSetPriceGuard(cur realm, t *testing.T) {
	tests := []struct {
		name                 string
		caller               address
		twapWindowSeconds    int64
		maxTwapTickDeviation int64
		expectedError        string
	}{
		{name: "admin sets the guard", caller: testAdminAddr, twapWindowSeconds: 600, maxTwapTickDeviation: 100},
		{name: "zero window disables the guard", caller: testAdminAddr, twapWindowSeconds: 0, maxTwapTickDeviation: 100},
		{name: "max window and deviation", caller: testAdminAddr, twapWindowSeconds: maxTwapWindowSeconds, maxTwapTickDeviation: maxTwapTickDeviationLimit},
		{name: "non-admin", caller: testMalloryAddr, twapWindowSeconds: 600, maxTwapTickDeviation: 100, expectedError: "unauthorized"},
		{name: "negative window", caller: testAdminAddr, twapWindowSeconds: -1, maxTwapTickDeviation: 100, expectedError: errInvalidConfig},
		{name: "window above the max", caller: testAdminAddr, twapWindowSeconds: maxTwapWindowSeconds + 1, maxTwapTickDeviation: 100, expectedError: errInvalidConfig},
		{name: "zero deviation", caller: testAdminAddr, twapWindowSeconds: 600, maxTwapTickDeviation: 0, expectedError: errInvalidConfig},
		{name: "deviation above the max", caller: testAdminAddr, twapWindowSeconds: 600, maxTwapTickDeviation: maxTwapTickDeviationLimit + 1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setPriceGuard(cross(cur), d, tt.twapWindowSeconds, tt.maxTwapTickDeviation)
				})
				return
			}

			setPriceGuard(cross(cur), d, tt.twapWindowSeconds, tt.maxTwapTickDeviation)
			uassert.Equal(t, tt.twapWindowSeconds, d.store.GetConfig().TwapWindowSeconds())
			uassert.Equal(t, tt.maxTwapTickDeviation, d.store.GetConfig().MaxTwapTickDeviation())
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

func TestWithdrawCreationFeeValidation(cur realm, t *testing.T) {
	treasury := testutils.TestAddress("treasury")

	tests := []struct {
		name          string
		caller        address
		recipient     address
		amount        int64
		expectedError string
	}{
		{name: "non-admin", caller: testMalloryAddr, recipient: treasury, amount: 1, expectedError: "unauthorized"},
		{name: "invalid recipient", caller: testAdminAddr, recipient: address(""), amount: 1, expectedError: errInvalidAddress},
		{name: "zero amount", caller: testAdminAddr, recipient: treasury, amount: 0, expectedError: errInvalidAmount},
		{name: "negative amount", caller: testAdminAddr, recipient: treasury, amount: -1, expectedError: errInvalidAmount},
		{name: "more than pending", caller: testAdminAddr, recipient: treasury, amount: 1, expectedError: errInsufficientCreationFee},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			// Pending protocol fees of the same token are not creation fees.
			d.store.GetPendingProtocolFees().Set(testFooPath, int64(100))
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				withdrawCreationFee(cross(cur), d, testFooPath, tt.recipient, tt.amount)
			})
		})
	}
}

func TestAdminCallsRejectedWhileExecuting(cur realm, t *testing.T) {
	tests := []struct {
		name string
		call func(d *dcaOrderImpl, rlm realm)
	}{
		{name: "protocol fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetProtocolFeeRate(0, rlm, 30) }},
		{name: "creation fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetCreationFeeRate(0, rlm, 30) }},
		{name: "execution fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, 10) }},
		{name: "order limits", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 10, 100) }},
		{name: "price guard", call: func(d *dcaOrderImpl, rlm realm) { d.SetPriceGuard(0, rlm, 600, 100) }},
		{name: "min execution gap rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetMinExecutionGapRate(0, rlm, 2_500) }},
		{name: "claim batch size", call: func(d *dcaOrderImpl, rlm realm) { d.SetMaxClaimBatchSize(0, rlm, 10) }},
		{name: "add interval", call: func(d *dcaOrderImpl, rlm realm) { d.AddAllowedInterval(0, rlm, 120) }},
		{name: "remove interval", call: func(d *dcaOrderImpl, rlm realm) { d.RemoveAllowedInterval(0, rlm, 60) }},
		{name: "withdraw creation fee", call: func(d *dcaOrderImpl, rlm realm) { d.WithdrawCreationFee(0, rlm, testFooPath, testAdminAddr, 1) }},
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
		restricted    bool // ExecuteGroup assigned to DCAKeeperRole
		granted       bool // testKeeperAddr holds DCAKeeperRole
		closed        bool // the DCA target is closed
		expectedPanic bool
	}{
		{name: "public by default", expectedPanic: false},
		{name: "restricted, keeper", restricted: true, granted: true, expectedPanic: false},
		{name: "restricted, not a keeper", restricted: true, granted: false, expectedPanic: true},
		{name: "closed target", closed: true, expectedPanic: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))
			if tt.restricted {
				keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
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
			keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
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
