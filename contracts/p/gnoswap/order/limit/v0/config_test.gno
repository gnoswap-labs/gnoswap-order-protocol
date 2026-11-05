package limit

import (
	"errors"
	"testing"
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
			config := NewConfig(15, 100, 1, 2, 3, 100)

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
	config := NewConfig(15, 100, 1, 2, 3, 100)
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
			config := NewConfig(15, 100, 1, 2, 3, 100)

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

func TestConfigDustThreshold(t *testing.T) {
	config := NewConfig(15, 100, 1, 2, 3, 100)
	if got := config.DustThreshold(); got != 100 {
		t.Fatalf("DustThreshold() = %d, want 100", got)
	}

	config.SetDustThreshold(0)

	if got := config.DustThreshold(); got != 0 {
		t.Fatalf("DustThreshold() after SetDustThreshold(0) = %d, want 0", got)
	}
}
