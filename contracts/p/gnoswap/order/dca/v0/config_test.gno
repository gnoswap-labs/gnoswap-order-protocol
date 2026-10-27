package dca

import (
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

func TestConfigSetProtocolFeeRate(t *testing.T) {
	tests := []struct {
		name            string
		protocolFeeRate int64
		expected        int64
		expectedError   error
	}{
		{name: "zero", protocolFeeRate: 0, expected: 0},
		{name: "typical", protocolFeeRate: 30, expected: 30},
		{name: "maximum", protocolFeeRate: MaxProtocolFeeRate, expected: MaxProtocolFeeRate},
		{name: "negative keeps the previous rate", protocolFeeRate: -1, expected: 0, expectedError: ErrInvalidInput},
		{name: "above maximum keeps the previous rate", protocolFeeRate: MaxProtocolFeeRate + 1, expected: 0, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := newTestConfig(testIntervals())

			err := config.SetProtocolFeeRate(tt.protocolFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
			} else {
				uassert.NoError(t, err)
			}

			uassert.Equal(t, tt.expected, config.ProtocolFeeRate())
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
