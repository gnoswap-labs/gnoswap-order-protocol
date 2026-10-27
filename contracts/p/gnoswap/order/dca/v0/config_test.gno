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

	clone := config.Clone()
	uassert.Equal(t, int64(30), clone.MaxClaimBatchSize())
	uassert.Equal(t, int64(30), clone.ProtocolFeeRate())
	assertIntervals(t, testIntervals(), clone)

	clone.SetMaxClaimBatchSize(1)
	clone.SetProtocolFeeRate(1)

	uassert.Equal(t, int64(30), config.MaxClaimBatchSize())
	uassert.Equal(t, int64(30), config.ProtocolFeeRate())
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
