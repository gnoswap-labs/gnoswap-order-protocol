package impl

import (
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

var (
	testMalloryAddr = testutils.TestAddress("mallory")
	testFooPath     = "gno.land/r/onbloc/foo.FOO"
	testBarPath     = "gno.land/r/onbloc/bar.BAR"
)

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

	config, err := d.GetConfig()
	uassert.NoError(t, err)
	config.SetMaxClaimBatchSize(1)
	config.SetExecutionFeeRate(1)

	uassert.Equal(t, defaultMaxClaimBatchSize, d.store.GetConfig().MaxClaimBatchSize())
	uassert.Equal(t, defaultExecutionFeeRate, d.store.GetConfig().ExecutionFeeRate())
}

func getTestConfig(cur realm) *pdca.Config {
	config, err := newTestDCAOrder(cur).GetConfig()
	if err != nil {
		panic(err)
	}

	return config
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
