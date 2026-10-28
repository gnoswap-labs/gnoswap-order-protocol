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
		{name: "max execution count", actual: func(cur realm) any { return getTestConfig(cur).MaxExecutionCount() }, expected: int64(10_000)},
		{name: "max claim batch size", actual: func(cur realm) any { return getTestConfig(cur).MaxClaimBatchSize() }, expected: int64(50)},
		{name: "protocol fee rate", actual: func(cur realm) any { return getTestConfig(cur).ProtocolFeeRate() }, expected: defaultProtocolFeeRate},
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
	config.SetProtocolFeeRate(1)

	uassert.Equal(t, defaultMaxClaimBatchSize, d.store.GetConfig().MaxClaimBatchSize())
	uassert.Equal(t, defaultProtocolFeeRate, d.store.GetConfig().ProtocolFeeRate())
}

func getTestConfig(cur realm) *pdca.Config {
	config, err := newTestDCAOrder(cur).GetConfig()
	if err != nil {
		panic(err)
	}

	return config
}
