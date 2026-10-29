package limit

import (
	"math"
	"testing"
)

func TestCumulativeExecutionFeeRoundingAndBounds(t *testing.T) {
	tests := []struct {
		name             string
		grossOutput      int64
		executionFeeRate int64
		expected         int64
		expectedError    error
	}{
		{name: "zero gross", grossOutput: 0, executionFeeRate: 50, expected: 0},
		{name: "rounds down", grossOutput: 199, executionFeeRate: 50, expected: 0},
		{name: "reaches one execution fee unit", grossOutput: 200, executionFeeRate: 50, expected: 1},
		{name: "maximum transfer amount", grossOutput: math.MaxInt64, executionFeeRate: 50, expected: 46_116_860_184_273_879},
		{name: "maximum execution fee rate", grossOutput: 1_000, executionFeeRate: MaxExecutionFeeRate, expected: 100},
		{name: "negative gross", grossOutput: -1, executionFeeRate: 50, expectedError: ErrInsufficientOutput},
		{name: "negative execution fee rate", grossOutput: 1, executionFeeRate: -1, expectedError: ErrInvalidExecutionFeeRate},
		{name: "execution fee rate above maximum", grossOutput: 1, executionFeeRate: MaxExecutionFeeRate + 1, expectedError: ErrInvalidExecutionFeeRate},
		{name: "execution fee rate reaches denominator", grossOutput: 1, executionFeeRate: BpsDenominator, expectedError: ErrInvalidExecutionFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionFee, err := CumulativeExecutionFee(tt.grossOutput, tt.executionFeeRate)
			if tt.expectedError != nil {
				assertModelError(t, err, tt.expectedError)
				return
			}

			if err != nil {
				t.Fatalf("CumulativeExecutionFee() error = %v", err)
			}

			if executionFee != tt.expected {
				t.Fatalf("CumulativeExecutionFee(%d, %d) = %d, want %d", tt.grossOutput, tt.executionFeeRate, executionFee, tt.expected)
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
