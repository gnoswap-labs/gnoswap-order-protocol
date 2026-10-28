package limit

import (
	"math"
	"testing"
)

func TestCumulativeExecutionFeeRoundingAndBounds(t *testing.T) {
	tests := []struct {
		name            string
		grossOutput     int64
		executionFeeBps int64
		expected        int64
		expectedError   error
	}{
		{name: "zero gross", grossOutput: 0, executionFeeBps: 50, expected: 0},
		{name: "rounds down", grossOutput: 199, executionFeeBps: 50, expected: 0},
		{name: "reaches one fee unit", grossOutput: 200, executionFeeBps: 50, expected: 1},
		{name: "maximum transfer amount", grossOutput: math.MaxInt64, executionFeeBps: 50, expected: 46_116_860_184_273_879},
		{name: "negative gross", grossOutput: -1, executionFeeBps: 50, expectedError: ErrInsufficientOutput},
		{name: "negative fee", grossOutput: 1, executionFeeBps: -1, expectedError: ErrInvalidFeeBps},
		{name: "fee reaches denominator", grossOutput: 1, executionFeeBps: BpsDenominator, expectedError: ErrInvalidFeeBps},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			fee, err := CumulativeExecutionFee(tt.grossOutput, tt.executionFeeBps)
			if tt.expectedError != nil {
				assertModelError(t, err, tt.expectedError)
				return
			}

			if err != nil {
				t.Fatalf("CumulativeExecutionFee() error = %v", err)
			}

			if fee != tt.expected {
				t.Fatalf("CumulativeExecutionFee(%d, %d) = %d, want %d", tt.grossOutput, tt.executionFeeBps, fee, tt.expected)
			}
		})
	}
}

func TestMinimumOutputWidenedAtInt64Boundary(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", math.MaxInt64, math.MaxInt64, 0, 0, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	minimum, err := order.MinimumUserOutput(math.MaxInt64)
	if err != nil {
		t.Fatalf("MinimumUserOutput() error = %v", err)
	}

	if minimum != math.MaxInt64 {
		t.Fatalf("MinimumUserOutput(MaxInt64) = %d, want %d", minimum, math.MaxInt64)
	}

	routerMinimum, err := order.GetMinimumOutput(math.MaxInt64)
	if err != nil {
		t.Fatalf("GetMinimumOutput() error = %v", err)
	}

	if routerMinimum != math.MaxInt64 {
		t.Fatalf("GetMinimumOutput(MaxInt64) = %d, want %d", routerMinimum, math.MaxInt64)
	}
}
