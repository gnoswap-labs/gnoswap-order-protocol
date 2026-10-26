package impl

import (
	"strings"
	"testing"

	"gno.land/p/gnoswap/order/access/manager/v0"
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

func setCreationFeeBps(cur realm, d *dcaOrderImpl, feeBps int64) {
	d.SetCreationFeeBps(0, cur, feeBps)
}

func setExecutionFeeBps(cur realm, d *dcaOrderImpl, feeBps int64) {
	d.SetExecutionFeeBps(0, cur, feeBps)
}

func setOrderLimits(cur realm, d *dcaOrderImpl, minAmount int64, maxExecutions int64) {
	d.SetOrderLimits(0, cur, minAmount, maxExecutions)
}

func setPriceGuard(cur realm, d *dcaOrderImpl, twapWindow int64, maxTickDeviation int64) {
	d.SetPriceGuard(0, cur, twapWindow, maxTickDeviation)
}

func setExecutionGap(cur realm, d *dcaOrderImpl, gapBps int64) {
	d.SetExecutionGap(0, cur, gapBps)
}

func setMaxSettleBatch(cur realm, d *dcaOrderImpl, maxSettleBatch int64) {
	d.SetMaxSettleBatch(0, cur, maxSettleBatch)
}

func addAllowedInterval(cur realm, d *dcaOrderImpl, interval int64) {
	d.AddAllowedInterval(0, cur, interval)
}

func removeAllowedInterval(cur realm, d *dcaOrderImpl, interval int64) {
	d.RemoveAllowedInterval(0, cur, interval)
}

func withdrawFee(cur realm, d *dcaOrderImpl, tokenPath string, recipient address, amount int64) {
	d.WithdrawFee(0, cur, tokenPath, recipient, amount)
}

func TestDefaultConfig(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		expected string
	}{
		{name: "creation fee", expected: `"creationFeeBps":"0"`},
		{name: "execution fee", expected: `"executionFeeBps":"0"`},
		{name: "min amount per execution", expected: `"minAmountPerExecution":"1"`},
		{name: "max total executions", expected: `"maxTotalExecutions":"10000"`},
		{name: "twap window", expected: `"twapWindow":"300"`},
		{name: "max tick deviation", expected: `"maxTickDeviation":"200"`},
		{name: "min execution gap", expected: `"minExecutionGapBps":"5000"`},
		{name: "max settle batch", expected: `"maxSettleBatch":"50"`},
		{name: "allowed intervals", expected: `"allowedIntervals":["60","3600","86400","604800","2592000"]`},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			config := newTestDCAOrder(cur).GetConfigJSON()

			uassert.True(t, strings.Contains(config, tt.expected), config)
		})
	}
}

func TestSetCreationFeeBps(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		feeBps        int64
		expectedError string
	}{
		{name: "admin sets the fee", caller: testAdminAddr, feeBps: 30},
		{name: "admin sets the max fee", caller: testAdminAddr, feeBps: maxCreationFeeBps},
		{name: "non-admin", caller: testMalloryAddr, feeBps: 30, expectedError: "unauthorized"},
		{name: "above the max", caller: testAdminAddr, feeBps: maxCreationFeeBps + 1, expectedError: errInvalidConfig},
		{name: "negative", caller: testAdminAddr, feeBps: -1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setCreationFeeBps(cross(cur), d, tt.feeBps)
				})
				return
			}

			setCreationFeeBps(cross(cur), d, tt.feeBps)
			uassert.Equal(t, tt.feeBps, d.store.GetConfig().CreationFeeBps())
		})
	}
}

func TestSetExecutionFeeBps(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		feeBps        int64
		expectedError string
	}{
		{name: "admin sets the fee", caller: testAdminAddr, feeBps: 10},
		{name: "admin sets the max fee", caller: testAdminAddr, feeBps: maxExecutionFeeBps},
		{name: "non-admin", caller: testMalloryAddr, feeBps: 10, expectedError: "unauthorized"},
		{name: "above the max", caller: testAdminAddr, feeBps: maxExecutionFeeBps + 1, expectedError: errInvalidConfig},
		{name: "negative", caller: testAdminAddr, feeBps: -1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setExecutionFeeBps(cross(cur), d, tt.feeBps)
				})
				return
			}

			setExecutionFeeBps(cross(cur), d, tt.feeBps)
			uassert.Equal(t, tt.feeBps, d.store.GetConfig().ExecutionFeeBps())
		})
	}
}

func TestSetOrderLimits(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		minAmount     int64
		maxExecutions int64
		expectedError string
	}{
		{name: "admin sets the limits", caller: testAdminAddr, minAmount: 10, maxExecutions: 100},
		{name: "admin sets the hard max", caller: testAdminAddr, minAmount: 1, maxExecutions: hardMaxTotalExecutions},
		{name: "non-admin", caller: testMalloryAddr, minAmount: 10, maxExecutions: 100, expectedError: "unauthorized"},
		{name: "zero min amount", caller: testAdminAddr, minAmount: 0, maxExecutions: 100, expectedError: errInvalidConfig},
		{name: "zero max executions", caller: testAdminAddr, minAmount: 1, maxExecutions: 0, expectedError: errInvalidConfig},
		{name: "above the hard max", caller: testAdminAddr, minAmount: 1, maxExecutions: hardMaxTotalExecutions + 1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setOrderLimits(cross(cur), d, tt.minAmount, tt.maxExecutions)
				})
				return
			}

			setOrderLimits(cross(cur), d, tt.minAmount, tt.maxExecutions)
			uassert.Equal(t, tt.minAmount, d.store.GetConfig().MinAmountPerExecution())
			uassert.Equal(t, tt.maxExecutions, d.store.GetConfig().MaxTotalExecutions())
		})
	}
}

func TestSetPriceGuard(cur realm, t *testing.T) {
	tests := []struct {
		name             string
		caller           address
		twapWindow       int64
		maxTickDeviation int64
		expectedError    string
	}{
		{name: "admin sets the guard", caller: testAdminAddr, twapWindow: 600, maxTickDeviation: 100},
		{name: "zero window disables the guard", caller: testAdminAddr, twapWindow: 0, maxTickDeviation: 100},
		{name: "max window and deviation", caller: testAdminAddr, twapWindow: maxTwapWindow, maxTickDeviation: maxTickDeviationCap},
		{name: "non-admin", caller: testMalloryAddr, twapWindow: 600, maxTickDeviation: 100, expectedError: "unauthorized"},
		{name: "negative window", caller: testAdminAddr, twapWindow: -1, maxTickDeviation: 100, expectedError: errInvalidConfig},
		{name: "window above the max", caller: testAdminAddr, twapWindow: maxTwapWindow + 1, maxTickDeviation: 100, expectedError: errInvalidConfig},
		{name: "zero deviation", caller: testAdminAddr, twapWindow: 600, maxTickDeviation: 0, expectedError: errInvalidConfig},
		{name: "deviation above the max", caller: testAdminAddr, twapWindow: 600, maxTickDeviation: maxTickDeviationCap + 1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setPriceGuard(cross(cur), d, tt.twapWindow, tt.maxTickDeviation)
				})
				return
			}

			setPriceGuard(cross(cur), d, tt.twapWindow, tt.maxTickDeviation)
			uassert.Equal(t, tt.twapWindow, d.store.GetConfig().TwapWindow())
			uassert.Equal(t, tt.maxTickDeviation, d.store.GetConfig().MaxTickDeviation())
		})
	}
}

func TestSetExecutionGap(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		gapBps        int64
		expectedError string
	}{
		{name: "admin sets the gap", caller: testAdminAddr, gapBps: 2_500},
		{name: "no gap", caller: testAdminAddr, gapBps: 0},
		{name: "full interval", caller: testAdminAddr, gapBps: 10_000},
		{name: "non-admin", caller: testMalloryAddr, gapBps: 2_500, expectedError: "unauthorized"},
		{name: "negative", caller: testAdminAddr, gapBps: -1, expectedError: errInvalidConfig},
		{name: "above a full interval", caller: testAdminAddr, gapBps: 10_001, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setExecutionGap(cross(cur), d, tt.gapBps)
				})
				return
			}

			setExecutionGap(cross(cur), d, tt.gapBps)
			uassert.Equal(t, tt.gapBps, d.store.GetConfig().MinExecutionGapBps())
		})
	}
}

func TestSetMaxSettleBatch(cur realm, t *testing.T) {
	tests := []struct {
		name           string
		caller         address
		maxSettleBatch int64
		expectedError  string
	}{
		{name: "admin sets the batch", caller: testAdminAddr, maxSettleBatch: 10},
		{name: "admin sets the hard max", caller: testAdminAddr, maxSettleBatch: hardMaxSettleBatch},
		{name: "non-admin", caller: testMalloryAddr, maxSettleBatch: 10, expectedError: "unauthorized"},
		{name: "zero", caller: testAdminAddr, maxSettleBatch: 0, expectedError: errInvalidConfig},
		{name: "negative", caller: testAdminAddr, maxSettleBatch: -1, expectedError: errInvalidConfig},
		{name: "above the hard max", caller: testAdminAddr, maxSettleBatch: hardMaxSettleBatch + 1, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setMaxSettleBatch(cross(cur), d, tt.maxSettleBatch)
				})
				return
			}

			setMaxSettleBatch(cross(cur), d, tt.maxSettleBatch)
			uassert.Equal(t, tt.maxSettleBatch, d.store.GetConfig().MaxSettleBatch())
		})
	}
}

func TestAddAllowedInterval(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		interval      int64
		expected      string
		expectedError string
	}{
		{
			name:     "inserted in ascending order",
			caller:   testAdminAddr,
			interval: 120,
			expected: `"allowedIntervals":["60","120","3600","86400","604800","2592000"]`,
		},
		{
			name:     "max bound",
			caller:   testAdminAddr,
			interval: maxIntervalBound,
			expected: `"allowedIntervals":["60","3600","86400","604800","2592000","31536000"]`,
		},
		{name: "non-admin", caller: testMalloryAddr, interval: 120, expectedError: "unauthorized"},
		{name: "zero", caller: testAdminAddr, interval: 0, expectedError: errInvalidInterval},
		{name: "below the min bound", caller: testAdminAddr, interval: minIntervalBound - 1, expectedError: errInvalidInterval},
		{name: "above the max bound", caller: testAdminAddr, interval: maxIntervalBound + 1, expectedError: errInvalidInterval},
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
			uassert.True(t, strings.Contains(d.GetConfigJSON(), tt.expected), d.GetConfigJSON())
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

func containsInterval(intervals []int64, interval int64) bool {
	for _, v := range intervals {
		if v == interval {
			return true
		}
	}

	return false
}

func TestWithdrawFeeValidation(cur realm, t *testing.T) {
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
		{name: "more than pending", caller: testAdminAddr, recipient: treasury, amount: 1, expectedError: errInsufficientFee},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				withdrawFee(cross(cur), d, testFooPath, tt.recipient, tt.amount)
			})
		})
	}
}

func TestAdminCallsRejectedWhileExecuting(cur realm, t *testing.T) {
	tests := []struct {
		name string
		call func(d *dcaOrderImpl, rlm realm)
	}{
		{name: "creation fee", call: func(d *dcaOrderImpl, rlm realm) { d.SetCreationFeeBps(0, rlm, 30) }},
		{name: "execution fee", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeBps(0, rlm, 10) }},
		{name: "order limits", call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 10, 100) }},
		{name: "price guard", call: func(d *dcaOrderImpl, rlm realm) { d.SetPriceGuard(0, rlm, 600, 100) }},
		{name: "execution gap", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionGap(0, rlm, 2_500) }},
		{name: "settle batch", call: func(d *dcaOrderImpl, rlm realm) { d.SetMaxSettleBatch(0, rlm, 10) }},
		{name: "add interval", call: func(d *dcaOrderImpl, rlm realm) { d.AddAllowedInterval(0, rlm, 120) }},
		{name: "remove interval", call: func(d *dcaOrderImpl, rlm realm) { d.RemoveAllowedInterval(0, rlm, 60) }},
		{name: "withdraw fee", call: func(d *dcaOrderImpl, rlm realm) { d.WithdrawFee(0, rlm, testFooPath, testAdminAddr, 1) }},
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
