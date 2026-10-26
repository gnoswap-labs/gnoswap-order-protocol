package limit

import (
	"errors"
	"testing"
)

func TestNewOrderRejectsInvalidDomainTerms(t *testing.T) {
	tests := []struct {
		name          string
		amountIn      int64
		minAmountOut  int64
		slippageBps   int64
		feeBps        int64
		expectedError error
	}{
		{name: "nonpositive input", amountIn: 0, minAmountOut: 1, expectedError: ErrInvalidAmountIn},
		{name: "nonpositive minimum", amountIn: 1, minAmountOut: 0, expectedError: ErrInvalidMinAmountOut},
		{name: "negative slippage", amountIn: 1, minAmountOut: 1, slippageBps: -1, expectedError: ErrInvalidSlippage},
		{name: "excessive slippage", amountIn: 1, minAmountOut: 1, slippageBps: MaxSlippageBps + 1, expectedError: ErrInvalidSlippage},
		{name: "negative fee", amountIn: 1, minAmountOut: 1, feeBps: -1, expectedError: ErrInvalidFeeBps},
		{name: "fee reaches denominator", amountIn: 1, minAmountOut: 1, feeBps: BpsDenominator, expectedError: ErrInvalidFeeBps},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := NewOrder(1, address("g1owner"), "pool", "in", "out", tt.amountIn, tt.minAmountOut, tt.slippageBps, tt.feeBps, address("g1fee"), 100, 200)
			if !errors.Is(err, tt.expectedError) {
				t.Fatalf("NewOrder() error = %v, want %v", err, tt.expectedError)
			}
		})
	}
}

func TestMinimumUserOutputRoundsFractionUp(t *testing.T) {
	order := newModelTestOrder(t, 3, 2, 0)

	minimum, err := order.MinimumUserOutput(1)
	if err != nil {
		t.Fatalf("MinimumUserOutput() error = %v", err)
	}
	if minimum != 1 {
		t.Fatalf("MinimumUserOutput(1) = %d, want 1", minimum)
	}

	minimum, err = order.GetMinimumOutput(1)
	if err != nil {
		t.Fatalf("GetMinimumOutput() error = %v", err)
	}
	if minimum != 1 {
		t.Fatalf("GetMinimumOutput(1) = %d, want 1", minimum)
	}
}

func TestCumulativeExecutionFeeAcrossSplitFills(t *testing.T) {
	order := newModelTestOrder(t, 20, 1, 0)

	if err := order.ApplyFill(10, 100, 101); err != nil {
		t.Fatalf("first ApplyFill() error = %v", err)
	}
	if order.ExecutionFee() != 0 {
		t.Fatalf("first cumulative fee = %d, want 0", order.ExecutionFee())
	}
	if err := order.ApplyFill(10, 100, 102); err != nil {
		t.Fatalf("second ApplyFill() error = %v", err)
	}

	if order.FilledInput() != 20 || order.GrossOutput() != 200 || order.ExecutionFee() != 1 {
		t.Fatalf("accounting = (filled %d, gross %d, fee %d), want (20, 200, 1)", order.FilledInput(), order.GrossOutput(), order.ExecutionFee())
	}
	if order.Status() != OrderStatusExecuted || order.RemainingInput() != 0 {
		t.Fatalf("status/remaining = (%s, %d), want (EXECUTED, 0)", order.Status(), order.RemainingInput())
	}
}

func TestGetMinimumOutputIncludesIncrementalFee(t *testing.T) {
	order := newModelTestOrder(t, 1_000, 1_000, 100)

	minimumUserOutput, err := order.MinimumUserOutput(500)
	if err != nil {
		t.Fatalf("MinimumUserOutput() error = %v", err)
	}
	if minimumUserOutput != 495 {
		t.Fatalf("MinimumUserOutput(500) = %d, want 495", minimumUserOutput)
	}

	firstMinimum, err := order.GetMinimumOutput(500)
	if err != nil {
		t.Fatalf("first GetMinimumOutput() error = %v", err)
	}
	if firstMinimum != 497 {
		t.Fatalf("first GetMinimumOutput(500) = %d, want 497", firstMinimum)
	}
	if err := order.ApplyFill(500, firstMinimum, 101); err != nil {
		t.Fatalf("first ApplyFill() error = %v", err)
	}
	if firstMinimum-(order.ExecutionFee()) != minimumUserOutput {
		t.Fatalf("first user output = %d, want %d", firstMinimum-order.ExecutionFee(), minimumUserOutput)
	}

	feeBefore := order.ExecutionFee()
	secondMinimum, err := order.GetMinimumOutput(500)
	if err != nil {
		t.Fatalf("second GetMinimumOutput() error = %v", err)
	}
	if secondMinimum != 497 {
		t.Fatalf("second GetMinimumOutput(500) = %d, want 497", secondMinimum)
	}
	if err := order.ApplyFill(500, secondMinimum, 102); err != nil {
		t.Fatalf("second ApplyFill() error = %v", err)
	}
	incrementalFee := order.ExecutionFee() - feeBefore
	if secondMinimum-incrementalFee != minimumUserOutput {
		t.Fatalf("second user output = %d, want %d", secondMinimum-incrementalFee, minimumUserOutput)
	}
	if order.GrossOutput() != 994 || order.ExecutionFee() != 4 {
		t.Fatalf("cumulative gross/fee = (%d, %d), want (994, 4)", order.GrossOutput(), order.ExecutionFee())
	}
}

func TestRejectedFillLeavesAccountingUnchanged(t *testing.T) {
	order := newModelTestOrder(t, 1_000, 1_000, 0)
	if err := order.ApplyFill(500, 503, 101); err != nil {
		t.Fatalf("initial ApplyFill() error = %v", err)
	}

	filledBefore := order.FilledInput()
	remainingBefore := order.RemainingInput()
	grossBefore := order.GrossOutput()
	feeBefore := order.ExecutionFee()
	statusBefore := order.Status()

	err := order.ApplyFill(500, 500, 102)
	assertModelError(t, err, ErrSlippageExceeded)
	assertOrderAccounting(t, order, filledBefore, remainingBefore, grossBefore, feeBefore, statusBefore)
}

func TestCumulativeOutputOverflowLeavesAccountingUnchanged(t *testing.T) {
	order := newModelTestOrder(t, 2, 1, 0)
	if err := order.ApplyFill(1, MaxInt64, 101); err != nil {
		t.Fatalf("initial ApplyFill() error = %v", err)
	}

	filledBefore := order.FilledInput()
	remainingBefore := order.RemainingInput()
	grossBefore := order.GrossOutput()
	feeBefore := order.ExecutionFee()
	statusBefore := order.Status()

	err := order.ApplyFill(1, 1, 102)
	assertModelError(t, err, ErrAmountOverflow)
	assertOrderAccounting(t, order, filledBefore, remainingBefore, grossBefore, feeBefore, statusBefore)
}

func TestGetMinimumOutputRejectsGrossRequirementAboveTransferLimit(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "pool", "in", "out", 1, MaxInt64, 0, 50, address("g1fee"), 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	_, err = order.GetMinimumOutput(1)
	assertModelError(t, err, ErrAmountOverflow)
}

func TestOrderUsesExplicitTimeAndExpiryBoundary(t *testing.T) {
	order := newModelTestOrder(t, 10, 1, 0)
	if !order.IsActive(3_699) || order.IsActive(3_700) || !order.IsExpired(3_700) {
		t.Fatalf("active/expired state does not match explicit deadline boundary")
	}

	before := order.Clone()
	err := order.ApplyFill(1, 1, 3_700)
	assertModelError(t, err, ErrOrderExpired)
	assertOrderAccounting(t, order, before.FilledInput(), before.RemainingInput(), before.GrossOutput(), before.ExecutionFee(), before.Status())
}

func TestRefundInputAfterPartialFillIsIdempotent(t *testing.T) {
	order := newModelTestOrder(t, 20, 1, 0)
	if err := order.ApplyFill(5, 100, 101); err != nil {
		t.Fatalf("ApplyFill() error = %v", err)
	}

	if refund := order.RefundInput(); refund != 15 {
		t.Fatalf("first RefundInput() = %d, want 15", refund)
	}
	if refund := order.RefundInput(); refund != 0 {
		t.Fatalf("second RefundInput() = %d, want 0", refund)
	}
	if order.FilledInput() != 5 || order.RefundedInput() != 15 || order.RemainingInput() != 0 {
		t.Fatalf("input accounting = (filled %d, refunded %d, remaining %d), want (5, 15, 0)", order.FilledInput(), order.RefundedInput(), order.RemainingInput())
	}
}

func newModelTestOrder(t *testing.T, amountIn, minAmountOut, slippageBps int64) *Order {
	t.Helper()
	order, err := NewOrder(
		1,
		address("g1owner"),
		"gno.land/r/factory.ALPHA:gno.land/r/factory.BETA:500",
		"gno.land/r/factory.ALPHA",
		"gno.land/r/factory.BETA",
		amountIn,
		minAmountOut,
		slippageBps,
		50,
		address("g1devops"),
		100,
		3_700,
	)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}
	return order
}

func assertModelError(t *testing.T, actual, expected error) {
	t.Helper()
	if !errors.Is(actual, expected) {
		t.Fatalf("error = %v, want %v", actual, expected)
	}
}

func assertOrderAccounting(t *testing.T, order *Order, filledInput, remainingInput, grossOutput, executionFee int64, status OrderStatus) {
	t.Helper()
	if order.FilledInput() != filledInput || order.RemainingInput() != remainingInput || order.GrossOutput() != grossOutput || order.ExecutionFee() != executionFee || order.Status() != status {
		t.Fatalf("accounting changed: got (filled %d, remaining %d, gross %d, fee %d, status %s), want (%d, %d, %d, %d, %s)", order.FilledInput(), order.RemainingInput(), order.GrossOutput(), order.ExecutionFee(), order.Status(), filledInput, remainingInput, grossOutput, executionFee, status)
	}
}
