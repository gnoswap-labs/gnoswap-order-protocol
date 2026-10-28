package limit

import (
	"math"
	"testing"
)

func TestCumulativeProtocolFeeRoundingAndBounds(t *testing.T) {
	tests := []struct {
		name            string
		grossOutput     int64
		protocolFeeRate int64
		expected        int64
		expectedError   error
	}{
		{name: "zero gross", grossOutput: 0, protocolFeeRate: 50, expected: 0},
		{name: "rounds down", grossOutput: 199, protocolFeeRate: 50, expected: 0},
		{name: "reaches one protocol fee unit", grossOutput: 200, protocolFeeRate: 50, expected: 1},
		{name: "maximum transfer amount", grossOutput: math.MaxInt64, protocolFeeRate: 50, expected: 46_116_860_184_273_879},
		{name: "maximum protocol fee rate", grossOutput: 1_000, protocolFeeRate: MaxProtocolFeeRate, expected: 100},
		{name: "negative gross", grossOutput: -1, protocolFeeRate: 50, expectedError: ErrInsufficientOutput},
		{name: "negative protocol fee rate", grossOutput: 1, protocolFeeRate: -1, expectedError: ErrInvalidProtocolFeeRate},
		{name: "protocol fee rate above maximum", grossOutput: 1, protocolFeeRate: MaxProtocolFeeRate + 1, expectedError: ErrInvalidProtocolFeeRate},
		{name: "protocol fee rate reaches denominator", grossOutput: 1, protocolFeeRate: BpsDenominator, expectedError: ErrInvalidProtocolFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			protocolFee, err := CumulativeProtocolFee(tt.grossOutput, tt.protocolFeeRate)
			if tt.expectedError != nil {
				assertModelError(t, err, tt.expectedError)
				return
			}

			if err != nil {
				t.Fatalf("CumulativeProtocolFee() error = %v", err)
			}

			if protocolFee != tt.expected {
				t.Fatalf("CumulativeProtocolFee(%d, %d) = %d, want %d", tt.grossOutput, tt.protocolFeeRate, protocolFee, tt.expected)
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
