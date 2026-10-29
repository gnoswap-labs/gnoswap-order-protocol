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
