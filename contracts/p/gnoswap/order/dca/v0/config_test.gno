package dca

import (
	"math"
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

// Intervals used by the tests, in seconds.
const (
	testMinute int64 = 60
	testHour   int64 = 60 * testMinute
	testDay    int64 = 24 * testHour
)

func testIntervals() []int64 {
	return []int64{testMinute, testHour, testDay, 7 * testDay, 30 * testDay}
}

func newTestConfig(intervals []int64) *Config {
	return NewConfig(1, 10, intervals)
}

// assertIntervals checks the allowed intervals of config, in order.
func assertIntervals(t *testing.T, expected []int64, config *Config) {
	t.Helper()

	actual := config.AllowedIntervals()
	uassert.Equal(t, len(expected), len(actual))

	for i := range expected {
		uassert.Equal(t, expected[i], actual[i])
	}
}

func TestNewConfig(t *testing.T) {
	tests := []struct {
		name     string
		actual   func(c *Config) any
		expected any
	}{
		{name: "min amount per execution", actual: func(c *Config) any { return c.MinAmountPerExecution() }, expected: int64(1)},
		{name: "max execution count", actual: func(c *Config) any { return c.MaxExecutionCount() }, expected: int64(10)},
		{name: "max claim batch size starts at zero", actual: func(c *Config) any { return c.MaxClaimBatchSize() }, expected: int64(0)},
		{name: "execution fee rate starts at zero", actual: func(c *Config) any { return c.ExecutionFeeRate() }, expected: int64(0)},
		{name: "allowed interval count", actual: func(c *Config) any { return len(c.AllowedIntervals()) }, expected: 5},
		{name: "minute has a single slot", actual: func(c *Config) any { return c.SlotStep(testMinute) }, expected: testMinute},
		{name: "day has a single slot", actual: func(c *Config) any { return c.SlotStep(testDay) }, expected: testDay},
		{name: "month has a single slot", actual: func(c *Config) any { return c.SlotStep(30 * testDay) }, expected: 30 * testDay},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(newTestConfig(testIntervals())))
		})
	}
}

func TestEmptyConfig(t *testing.T) {
	tests := []struct {
		name     string
		actual   func(c *Config) any
		expected any
	}{
		{name: "no allowed interval", actual: func(c *Config) any { return len(c.AllowedIntervals()) }, expected: 0},
		{name: "interval not allowed", actual: func(c *Config) any { return c.IsAllowedInterval(testMinute) }, expected: false},
		{name: "no slot step", actual: func(c *Config) any { return c.SlotStep(testMinute) }, expected: int64(0)},
		{name: "no slot allowed", actual: func(c *Config) any { return c.IsAllowedSlot(testMinute, 0) }, expected: false},
		{name: "slot step cannot be set", actual: func(c *Config) any { return c.SetSlotStep(testMinute, testMinute) == ErrInvalidInput }, expected: true},
		{name: "clone has no interval", actual: func(c *Config) any { return len(c.Clone().AllowedIntervals()) }, expected: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(newTestConfig([]int64{})))
		})
	}
}

func TestConfigSetters(t *testing.T) {
	tests := []struct {
		name     string
		set      func(c *Config)
		get      func(c *Config) int64
		expected int64
	}{
		{
			name:     "min amount per execution",
			set:      func(c *Config) { c.SetMinAmountPerExecution(5) },
			get:      func(c *Config) int64 { return c.MinAmountPerExecution() },
			expected: 5,
		},
		{
			name:     "max execution count",
			set:      func(c *Config) { c.SetMaxExecutionCount(20) },
			get:      func(c *Config) int64 { return c.MaxExecutionCount() },
			expected: 20,
		},
		{
			name:     "max claim batch size",
			set:      func(c *Config) { c.SetMaxClaimBatchSize(30) },
			get:      func(c *Config) int64 { return c.MaxClaimBatchSize() },
			expected: 30,
		},
		{
			name:     "creation fee rate",
			set:      func(c *Config) { c.SetCreationFeeRate(30) },
			get:      func(c *Config) int64 { return c.CreationFeeRate() },
			expected: 30,
		},
		{
			name:     "execution fee rate",
			set:      func(c *Config) { c.SetExecutionFeeRate(10) },
			get:      func(c *Config) int64 { return c.ExecutionFeeRate() },
			expected: 10,
		},
		{
			name:     "twap window seconds",
			set:      func(c *Config) { c.SetTwapWindowSeconds(600) },
			get:      func(c *Config) int64 { return c.TwapWindowSeconds() },
			expected: 600,
		},
		{
			name:     "max twap tick deviation",
			set:      func(c *Config) { c.SetMaxTwapTickDeviation(100) },
			get:      func(c *Config) int64 { return c.MaxTwapTickDeviation() },
			expected: 100,
		},
		{
			name:     "min execution gap rate",
			set:      func(c *Config) { c.SetMinExecutionGapRate(2_500) },
			get:      func(c *Config) int64 { return c.MinExecutionGapRate() },
			expected: 2_500,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())
			tt.set(config)

			uassert.Equal(t, tt.expected, tt.get(config))
		})
	}
}

func TestConfigSetExecutionFeeRate(t *testing.T) {
	tests := []struct {
		name             string
		executionFeeRate int64
		expected         int64
		expectedError    error
	}{
		{name: "zero", executionFeeRate: 0, expected: 0},
		{name: "typical", executionFeeRate: 30, expected: 30},
		{name: "maximum", executionFeeRate: MaxExecutionFeeRate, expected: MaxExecutionFeeRate},
		{name: "negative keeps the previous rate", executionFeeRate: -1, expected: 0, expectedError: ErrInvalidInput},
		{name: "above maximum keeps the previous rate", executionFeeRate: MaxExecutionFeeRate + 1, expected: 0, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())

			err := config.SetExecutionFeeRate(tt.executionFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
			} else {
				uassert.NoError(t, err)
			}

			uassert.Equal(t, tt.expected, config.ExecutionFeeRate())
		})
	}
}

func TestConfigClone(t *testing.T) {
	config := newTestConfig(testIntervals())
	config.SetMaxClaimBatchSize(30)
	config.SetProtocolFeeRate(30)
	config.SetCreationFeeRate(31)
	config.SetExecutionFeeRate(32)
	config.SetTwapWindowSeconds(33)
	config.SetMaxTwapTickDeviation(34)
	config.SetMinExecutionGapRate(35)

	clone := config.Clone()
	uassert.Equal(t, testHour, clone.SlotStep(testDay))
	uassert.Equal(t, int64(30), clone.MaxClaimBatchSize())
	uassert.Equal(t, int64(30), clone.ProtocolFeeRate())
	uassert.Equal(t, int64(31), clone.CreationFeeRate())
	uassert.Equal(t, int64(32), clone.ExecutionFeeRate())
	uassert.Equal(t, int64(33), clone.TwapWindowSeconds())
	uassert.Equal(t, int64(34), clone.MaxTwapTickDeviation())
	uassert.Equal(t, int64(35), clone.MinExecutionGapRate())
	assertIntervals(t, testIntervals(), clone)

	clone.SetMaxClaimBatchSize(1)
	clone.SetProtocolFeeRate(1)
	clone.SetCreationFeeRate(1)
	clone.SetExecutionFeeRate(1)
	clone.SetTwapWindowSeconds(1)
	clone.SetMaxTwapTickDeviation(1)
	clone.SetMinExecutionGapRate(1)
	clone.AddAllowedInterval(120)

	uassert.Equal(t, testHour, config.SlotStep(testDay))
	uassert.Equal(t, int64(30), config.MaxClaimBatchSize())
	uassert.Equal(t, int64(30), config.ProtocolFeeRate())
	uassert.Equal(t, int64(31), config.CreationFeeRate())
	uassert.Equal(t, int64(32), config.ExecutionFeeRate())
	uassert.Equal(t, int64(33), config.TwapWindowSeconds())
	uassert.Equal(t, int64(34), config.MaxTwapTickDeviation())
	uassert.Equal(t, int64(35), config.MinExecutionGapRate())
	assertIntervals(t, testIntervals(), config)
}

func TestNewConfigDisablesFeesAndGuards(t *testing.T) {
	config := newTestConfig(testIntervals())

	uassert.Equal(t, int64(0), config.CreationFeeRate())
	uassert.Equal(t, int64(0), config.ExecutionFeeRate())
	uassert.Equal(t, int64(0), config.ProtocolFeeRate())
	uassert.Equal(t, int64(0), config.TwapWindowSeconds())
	uassert.Equal(t, int64(0), config.MinExecutionGapRate())
}

func TestMaxProtocolFeeRateIsBasisPointDenominator(t *testing.T) {
	uassert.Equal(t, int64(10_000), BasisPointDenominator)
	uassert.Equal(t, BasisPointDenominator, MaxProtocolFeeRate)
}

func TestConfigIsAllowedInterval(t *testing.T) {
	tests := []struct {
		name     string
		interval int64
		expected bool
	}{
		{name: "first allowed interval", interval: testMinute, expected: true},
		{name: "last allowed interval", interval: 30 * testDay, expected: true},
		{name: "interval not in the list", interval: 120, expected: false},
		{name: "zero interval", interval: 0, expected: false},
		{name: "negative interval", interval: -testMinute, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())

			uassert.Equal(t, tt.expected, config.IsAllowedInterval(tt.interval))
		})
	}
}

func TestConfigSetSlotStep(t *testing.T) {
	tests := []struct {
		name          string
		interval      int64
		step          int64
		expected      int64
		expectedError error
	}{
		{name: "hourly slots of a day", interval: testDay, step: testHour, expected: testHour},
		{name: "single slot", interval: testDay, step: testDay, expected: testDay},
		{name: "step not dividing the interval", interval: testDay, step: 7 * testHour, expected: testDay, expectedError: ErrInvalidInput},
		{name: "zero step", interval: testDay, step: 0, expected: testDay, expectedError: ErrInvalidInput},
		{name: "negative step", interval: testDay, step: -testHour, expected: testDay, expectedError: ErrInvalidInput},
		{name: "interval not allowed", interval: 120, step: testMinute, expected: 0, expectedError: ErrInvalidInput},
		{name: "one-second slots", interval: testMinute, step: 1, expected: 1},
		{name: "daily slots of a month", interval: 30 * testDay, step: testDay, expected: testDay},
		{name: "step above the interval", interval: testHour, step: 2 * testHour, expected: testHour, expectedError: ErrInvalidInput},
		{name: "zero interval", interval: 0, step: testMinute, expected: 0, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())

			err := config.SetSlotStep(tt.interval, tt.step)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
			} else {
				uassert.NoError(t, err)
			}

			uassert.Equal(t, tt.expected, config.SlotStep(tt.interval))
		})
	}
}

func TestConfigIsAllowedSlot(t *testing.T) {
	tests := []struct {
		name       string
		interval   int64
		slotOffset int64
		expected   bool
	}{
		{name: "first slot", interval: testDay, slotOffset: 0, expected: true},
		{name: "step multiple", interval: testDay, slotOffset: 9 * testHour, expected: true},
		{name: "last slot", interval: testDay, slotOffset: 23 * testHour, expected: true},
		{name: "between steps", interval: testDay, slotOffset: 9*testHour + 1, expected: false},
		{name: "full interval", interval: testDay, slotOffset: testDay, expected: false},
		{name: "negative offset", interval: testDay, slotOffset: -testHour, expected: false},
		{name: "single-slot interval rejects other offsets", interval: testHour, slotOffset: testMinute, expected: false},
		{name: "single-slot interval allows offset 0", interval: testHour, slotOffset: 0, expected: true},
		{name: "interval not allowed", interval: 120, slotOffset: 0, expected: false},
		{name: "minute slot at offset 0", interval: testMinute, slotOffset: 0, expected: true},
		{name: "minute slot at another second", interval: testMinute, slotOffset: 30, expected: false},
		{name: "offset one step past the last slot", interval: testDay, slotOffset: 24 * testHour, expected: false},
		{name: "largest offset", interval: testDay, slotOffset: math.MaxInt64, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())
			uassert.NoError(t, config.SetSlotStep(testDay, testHour))

			uassert.Equal(t, tt.expected, config.IsAllowedSlot(tt.interval, tt.slotOffset))
		})
	}
}

func TestConfigSlotStepsAreCopied(t *testing.T) {
	tests := []struct {
		name   string
		mutate func(input []int64, config *Config)
	}{
		{
			name:   "input slice changed after NewConfig",
			mutate: func(input []int64, _ *Config) { input[2] = 1 },
		},
		{
			name:   "clone changed",
			mutate: func(_ []int64, config *Config) { config.Clone().SetSlotStep(testDay, testHour) },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			input := testIntervals()
			config := newTestConfig(input)
			tt.mutate(input, config)

			uassert.Equal(t, testDay, config.SlotStep(testDay))
			uassert.True(t, config.IsAllowedInterval(testDay))
		})
	}
}

func TestConfigAllowedIntervalsAreCopied(t *testing.T) {
	tests := []struct {
		name   string
		mutate func(input []int64, config *Config)
	}{
		{
			name:   "input slice changed after NewConfig",
			mutate: func(input []int64, _ *Config) { input[0] = 1 },
		},
		{
			name:   "returned slice changed",
			mutate: func(_ []int64, config *Config) { config.AllowedIntervals()[0] = 1 },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			input := testIntervals()
			config := newTestConfig(input)
			tt.mutate(input, config)

			assertIntervals(t, testIntervals(), config)
		})
	}
}

func TestConfigAddAllowedInterval(t *testing.T) {
	tests := []struct {
		name          string
		interval      int64
		expectedError error
		expected      []int64
	}{
		{
			name:     "inserted in ascending order",
			interval: 120,
			expected: []int64{testMinute, 120, testHour, testDay, 7 * testDay, 30 * testDay},
		},
		{
			name:     "appended after the largest",
			interval: 365 * testDay,
			expected: append(testIntervals(), 365*testDay),
		},
		{
			name:          "already allowed",
			interval:      testHour,
			expectedError: ErrIntervalExists,
			expected:      testIntervals(),
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())

			err := config.AddAllowedInterval(tt.interval)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
			} else {
				uassert.NoError(t, err)
			}
			assertIntervals(t, tt.expected, config)
		})
	}
}

func TestConfigRemoveAllowedInterval(t *testing.T) {
	tests := []struct {
		name          string
		interval      int64
		expectedError error
		expected      []int64
	}{
		{
			name:     "removes the first interval",
			interval: testMinute,
			expected: []int64{testHour, testDay, 7 * testDay, 30 * testDay},
		},
		{
			name:     "removes a middle interval",
			interval: testDay,
			expected: []int64{testMinute, testHour, 7 * testDay, 30 * testDay},
		},
		{
			name:          "not allowed",
			interval:      120,
			expectedError: ErrIntervalNotFound,
			expected:      testIntervals(),
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())

			err := config.RemoveAllowedInterval(tt.interval)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
			} else {
				uassert.NoError(t, err)
			}
			assertIntervals(t, tt.expected, config)
		})
	}
}
