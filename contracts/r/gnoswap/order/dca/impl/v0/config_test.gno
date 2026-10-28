package impl

import (
	"chain"
	"math"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	bptree "gno.land/p/nt/bptree/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/onbloc/foo"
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

func setMinExecutionGapRate(cur realm, d *dcaOrderImpl, minExecutionGapRate int64) {
	d.SetMinExecutionGapRate(0, cur, minExecutionGapRate)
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

	config := d.GetConfig()
	config.SetMaxClaimBatchSize(1)
	config.SetProtocolFeeRate(1)
	config.SetCreationFeeRate(1)
	config.SetExecutionFeeRate(1)
	config.SetMinExecutionGapRate(1)

	stored := d.store.GetConfig()
	uassert.Equal(t, defaultMaxClaimBatchSize, stored.MaxClaimBatchSize())
	uassert.Equal(t, defaultProtocolFeeRate, stored.ProtocolFeeRate())
	uassert.Equal(t, defaultCreationFeeRate, stored.CreationFeeRate())
	uassert.Equal(t, defaultExecutionFeeRate, stored.ExecutionFeeRate())
	uassert.Equal(t, defaultMinExecutionGapRate, stored.MinExecutionGapRate())
}

func getTestConfig(cur realm) *pdca.Config {
	config := newTestDCAOrder(cur).GetConfig()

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

func TestSetMaxSettleBatch(cur realm, t *testing.T) {
	tests := []struct {
		name           string
		caller         address
		maxSettleBatch int64
		expectedError  string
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
		{name: "protocol fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetProtocolFeeRate(0, rlm, 30) }, get: (*pdca.Config).ProtocolFeeRate, want: 30},
		{name: "creation fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetCreationFeeRate(0, rlm, 40) }, get: (*pdca.Config).CreationFeeRate, want: 40},
		{name: "execution fee rate", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, 5) }, get: (*pdca.Config).ExecutionFeeRate, want: 5},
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

				call := func() {
					callAs(cur, c.caller, func(_ int, rlm realm) { setter.call(d, rlm) })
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
		{name: "creation fee above the max", call: func(d *dcaOrderImpl, rlm realm) { d.SetCreationFeeRate(0, rlm, maxCreationFeeRate+1) }, get: (*pdca.Config).CreationFeeRate, expectedError: errInvalidConfig},
		{name: "creation fee at the smallest int64", call: func(d *dcaOrderImpl, rlm realm) { d.SetCreationFeeRate(0, rlm, math.MinInt64) }, get: (*pdca.Config).CreationFeeRate, expectedError: errInvalidConfig},
		{name: "execution fee above the max", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, maxExecutionFeeRate+1) }, get: (*pdca.Config).ExecutionFeeRate, expectedError: errInvalidConfig},
		{name: "execution fee at the largest int64", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, math.MaxInt64) }, get: (*pdca.Config).ExecutionFeeRate, expectedError: errInvalidConfig},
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

			outer := cur
			prevAddr := address("")
			call := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) {
					if tt.spoofed {
						rlm = outer // not the current crossing frame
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

// accrueCreationFee creates an order of owner that prepays a creation fee
// of feeAmount FOO at the max creation fee rate, and returns its ID.
func accrueCreationFee(cur realm, d *dcaOrderImpl, owner address, amountPerExecution int64) uint64 {
	d.store.GetConfig().SetCreationFeeRate(maxCreationFeeRate)
	fund(cur, owner, amountPerExecution*2)

	return createFundedOrderNoFund(cur, d, owner, amountPerExecution, 1)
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

func TestWithdrawCreationFee(cur realm, t *testing.T) {
	ensureStack(cur)

	treasury := testutils.TestAddress("treasury")

	tests := []struct {
		name              string
		caller            address
		amount            int64 // of the 100 FOO prepaid
		expectedRemaining int64
	}{
		{name: "partial withdrawal by admin", caller: testAdminAddr, amount: 40, expectedRemaining: 60},
		{name: "exact pending by admin", caller: testAdminAddr, amount: 100, expectedRemaining: 0},
		{name: "one unit by governance", caller: testGovernanceAddr, amount: 1, expectedRemaining: 99},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := accrueCreationFee(cur, d, testAliceAddr, 1000) // 10% of 1000
			uassert.Equal(t, int64(100), d.GetPendingCreationFeeAmount(testFooPath))

			// Other ledgers of the same and another token are not creation fees.
			d.store.GetPendingProtocolFees().Set(testFooPath, int64(7))
			d.store.GetPendingCreationFees().Set(testBarPath, int64(5))

			escrowBefore := foo.BalanceOf(testImplAddr)
			treasuryBefore := foo.BalanceOf(treasury)

			callAs(cur, tt.caller, func(_ int, rlm realm) {
				d.WithdrawCreationFee(0, rlm, testFooPath, treasury, tt.amount)
			})

			uassert.Equal(t, tt.expectedRemaining, d.GetPendingCreationFeeAmount(testFooPath))
			uassert.Equal(t, tt.expectedRemaining > 0, d.store.GetPendingCreationFees().Has(testFooPath))
			uassert.Equal(t, tt.amount, foo.BalanceOf(treasury)-treasuryBefore)
			uassert.Equal(t, tt.amount, escrowBefore-foo.BalanceOf(testImplAddr))
			uassert.Equal(t, int64(7), d.GetPendingProtocolFeeAmount(testFooPath))
			uassert.Equal(t, int64(5), d.GetPendingCreationFeeAmount(testBarPath))

			// The order's escrow is untouched: cancelling refunds its full input.
			refunded := int64(0)

			callAs(cur, testAliceAddr, func(_ int, rlm realm) { refunded, _ = d.CancelOrder(0, rlm, orderID) })
			uassert.Equal(t, int64(1000), refunded)
		})
	}
}

func TestWithdrawCreationFeeRejects(cur realm, t *testing.T) {
	ensureStack(cur)

	treasury := testutils.TestAddress("treasury")

	tests := []struct {
		name          string
		tokenPath     string
		recipient     address
		amount        int64
		expectedError string
	}{
		{name: "the realm itself as recipient", tokenPath: testFooPath, recipient: testImplAddr, amount: 1, expectedError: errInvalidAddress},
		{name: "malformed recipient", tokenPath: testFooPath, recipient: address("g1invalid"), amount: 1, expectedError: errInvalidAddress},
		{name: "one more than pending", tokenPath: testFooPath, recipient: treasury, amount: 101, expectedError: errInsufficientCreationFee},
		{name: "largest amount", tokenPath: testFooPath, recipient: treasury, amount: math.MaxInt64, expectedError: errInsufficientCreationFee},
		{name: "smallest amount", tokenPath: testFooPath, recipient: treasury, amount: math.MinInt64, expectedError: errInvalidAmount},
		{name: "token without creation fees", tokenPath: testBarPath, recipient: treasury, amount: 1, expectedError: errInsufficientCreationFee},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			accrueCreationFee(cur, d, testAliceAddr, 1000)

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testAdminAddr, func(_ int, rlm realm) {
					d.WithdrawCreationFee(0, rlm, tt.tokenPath, tt.recipient, tt.amount)
				})
			})
			uassert.Equal(t, int64(100), d.GetPendingCreationFeeAmount(testFooPath))
		})
	}
}

func TestGetPendingCreationFeeAmountOfLedger(t *testing.T) {
	ledger := bptree.NewBPTreeN(dcaBPTreeFanOut)
	ledger.Set(testFooPath, int64(42))
	ledger.Set(testBarPath, int64(math.MaxInt64))

	tests := []struct {
		name      string
		tokenPath string
		expected  int64
	}{
		{name: "token with fees", tokenPath: testFooPath, expected: 42},
		{name: "largest pending", tokenPath: testBarPath, expected: math.MaxInt64},
		{name: "token without fees", tokenPath: "gno.land/r/onbloc/baz.BAZ", expected: 0},
		{name: "empty token path", tokenPath: "", expected: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, getPendingCreationFeeAmount(ledger, tt.tokenPath))
		})
	}
}
