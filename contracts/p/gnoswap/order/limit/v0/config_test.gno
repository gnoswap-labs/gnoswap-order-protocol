package limit

import (
	"errors"
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestConfigSetExecutionFeeRate(t *testing.T) {
	tests := []struct {
		name                 string
		executionFeeRate     int64
		wantExecutionFeeRate int64
		wantError            error
	}{
		{name: "zero", executionFeeRate: 0, wantExecutionFeeRate: 0},
		{name: "typical", executionFeeRate: 30, wantExecutionFeeRate: 30},
		{name: "maximum", executionFeeRate: MaxExecutionFeeRate, wantExecutionFeeRate: MaxExecutionFeeRate},
		{name: "negative preserves previous rate", executionFeeRate: -1, wantExecutionFeeRate: 15, wantError: ErrInvalidExecutionFeeRate},
		{name: "above maximum preserves previous rate", executionFeeRate: MaxExecutionFeeRate + 1, wantExecutionFeeRate: 15, wantError: ErrInvalidExecutionFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := NewConfig(15, 100, 1, 2, 3)

			err := config.SetExecutionFeeRate(tt.executionFeeRate)
			if tt.wantError != nil {
				if !errors.Is(err, tt.wantError) {
					t.Fatalf("SetExecutionFeeRate(%d) error = %v, want %v", tt.executionFeeRate, err, tt.wantError)
				}
			} else if err != nil {
				t.Fatalf("SetExecutionFeeRate(%d) error = %v", tt.executionFeeRate, err)
			}

			if config.ExecutionFeeRate() != tt.wantExecutionFeeRate {
				t.Fatalf("ExecutionFeeRate() = %d, want %d", config.ExecutionFeeRate(), tt.wantExecutionFeeRate)
			}
		})
	}
}

func TestConfigMaxSlippageBps(t *testing.T) {
	config := NewConfig(15, 100, 1, 2, 3)
	if got := config.MaxSlippageBps(); got != DefaultMaxSlippageBps {
		t.Fatalf("MaxSlippageBps() = %d, want default %d", got, DefaultMaxSlippageBps)
	}

	tests := []struct {
		name            string
		maxSlippageBps  int64
		wantMaxSlippage int64
		wantError       error
	}{
		{name: "zero", maxSlippageBps: 0, wantMaxSlippage: 0},
		{name: "typical", maxSlippageBps: 250, wantMaxSlippage: 250},
		{name: "denominator", maxSlippageBps: BpsDenominator, wantMaxSlippage: BpsDenominator},
		{name: "negative preserves previous maximum", maxSlippageBps: -1, wantMaxSlippage: DefaultMaxSlippageBps, wantError: ErrInvalidSlippage},
		{name: "above denominator preserves previous maximum", maxSlippageBps: BpsDenominator + 1, wantMaxSlippage: DefaultMaxSlippageBps, wantError: ErrInvalidSlippage},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := NewConfig(15, 100, 1, 2, 3)

			err := config.SetMaxSlippageBps(tt.maxSlippageBps)
			if tt.wantError != nil {
				if !errors.Is(err, tt.wantError) {
					t.Fatalf("SetMaxSlippageBps(%d) error = %v, want %v", tt.maxSlippageBps, err, tt.wantError)
				}
			} else if err != nil {
				t.Fatalf("SetMaxSlippageBps(%d) error = %v", tt.maxSlippageBps, err)
			}

			if got := config.MaxSlippageBps(); got != tt.wantMaxSlippage {
				t.Fatalf("MaxSlippageBps() = %d, want %d", got, tt.wantMaxSlippage)
			}
		})
	}
}

func TestConfigClone(t *testing.T) {
	config := NewConfig(15, 100, 60, 3600, 50)
	uassert.NoError(t, config.SetMaxSlippageBps(300))

	clone := config.Clone()

	tests := []struct {
		name     string
		actual   int64
		expected int64
	}{
		{name: "execution fee rate", actual: clone.ExecutionFeeRate(), expected: 15},
		{name: "max slippage bps", actual: clone.MaxSlippageBps(), expected: 300},
		{name: "min making amount", actual: clone.MinMakingAmount(), expected: 100},
		{name: "min order duration", actual: clone.MinOrderDuration(), expected: 60},
		{name: "max order duration", actual: clone.MaxOrderDuration(), expected: 3600},
		{name: "max cleanup batch size", actual: clone.MaxCleanupBatchSize(), expected: 50},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual)
		})
	}

	// Changing the copy leaves the original untouched.
	uassert.NoError(t, clone.SetExecutionFeeRate(30))
	uassert.NoError(t, clone.SetMaxSlippageBps(10))
	clone.SetMinMakingAmount(1)
	clone.SetMinOrderDuration(1)
	clone.SetMaxOrderDuration(2)
	clone.SetMaxCleanupBatchSize(1)

	uassert.Equal(t, int64(15), config.ExecutionFeeRate())
	uassert.Equal(t, int64(300), config.MaxSlippageBps())
	uassert.Equal(t, int64(100), config.MinMakingAmount())
	uassert.Equal(t, int64(60), config.MinOrderDuration())
	uassert.Equal(t, int64(3600), config.MaxOrderDuration())
	uassert.Equal(t, int64(50), config.MaxCleanupBatchSize())
}
