package limit

import (
	"errors"
	"math"
	"testing"
)

func TestNewOrderRejectsInvalidDomainTerms(t *testing.T) {
	tests := []struct {
		name             string
		makingAmount     int64
		takingAmount     int64
		slippageBps      int64
		executionFeeRate int64
		expectedError    error
	}{
		{name: "nonpositive making amount", makingAmount: 0, takingAmount: 1, expectedError: ErrInvalidMakingAmount},
		{name: "nonpositive taking amount", makingAmount: 1, takingAmount: 0, expectedError: ErrInvalidTakingAmount},
		{name: "negative slippage", makingAmount: 1, takingAmount: 1, slippageBps: -1, expectedError: ErrInvalidSlippage},
		{name: "excessive slippage", makingAmount: 1, takingAmount: 1, slippageBps: BpsDenominator + 1, expectedError: ErrInvalidSlippage},
		{name: "negative execution fee rate", makingAmount: 1, takingAmount: 1, executionFeeRate: -1, expectedError: ErrInvalidExecutionFeeRate},
		{name: "execution fee rate above maximum", makingAmount: 1, takingAmount: 1, executionFeeRate: MaxExecutionFeeRate + 1, expectedError: ErrInvalidExecutionFeeRate},
		{name: "execution fee rate reaches denominator", makingAmount: 1, takingAmount: 1, executionFeeRate: BpsDenominator, expectedError: ErrInvalidExecutionFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			order, err := NewOrder(1, address("g1owner"), "in", "out", tt.makingAmount, tt.takingAmount, tt.slippageBps, tt.executionFeeRate, 100, 200)
			if !errors.Is(err, tt.expectedError) {
				t.Fatalf("NewOrder() error = %v, want %v", err, tt.expectedError)
			}

			if order != nil {
				t.Fatalf("NewOrder() returned an order with invalid terms")
			}
		})
	}
}

func TestNewOrderAcceptsMaximumIntrinsicSlippage(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", 100, 100, BpsDenominator, 0, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	if order.SlippageBps() != BpsDenominator {
		t.Fatalf("SlippageBps() = %d, want %d", order.SlippageBps(), BpsDenominator)
	}

	minimum, err := order.MinimumUserOutput(50)
	if err != nil {
		t.Fatalf("MinimumUserOutput(50) error = %v", err)
	}

	if minimum != 0 {
		t.Fatalf("MinimumUserOutput(50) = %d, want 0", minimum)
	}

	before := order.Clone()
	err = order.ApplyFill(50, 0, 101)
	assertModelError(t, err, ErrInsufficientOutput)
	assertOrderAccounting(t, order, before)

	if err := order.ApplyFill(50, 1, 101); err != nil {
		t.Fatalf("ApplyFill(50, 1) error = %v", err)
	}

	if order.FilledInput() != 50 || order.GrossOutput() != 1 {
		t.Fatalf("accounting = (filled %d, gross %d), want (50, 1)", order.FilledInput(), order.GrossOutput())
	}
}

func TestNewOrderAcceptsMaximumExecutionFeeRate(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", 1, 1, 0, MaxExecutionFeeRate, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	if order.ExecutionFeeRate() != MaxExecutionFeeRate {
		t.Fatalf("ExecutionFeeRate() = %d, want %d", order.ExecutionFeeRate(), MaxExecutionFeeRate)
	}
}

func TestNewOrderRejectsNonpositiveExpiry(t *testing.T) {
	for _, expiresAt := range []int64{-1, 0} {
		order, err := NewOrder(1, address("g1owner"), "in", "out", 1, 1, 0, 0, 100, expiresAt)
		assertModelError(t, err, ErrInvalidExpiresAt)

		if order != nil {
			t.Fatalf("NewOrder() returned an order with nonpositive expiry %d", expiresAt)
		}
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

func TestOwnerNetRatioAndSlippageBoundaries(t *testing.T) {
	tests := []struct {
		name         string
		slippageBps  int64
		minimum      int64
		belowMinimum int64
	}{
		{name: "exact ratio", minimum: 50, belowMinimum: 49},
		{name: "10% slippage (1000 bps)", slippageBps: 1_000, minimum: 45, belowMinimum: 44},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			order, err := NewOrder(1, address("g1owner"), "in", "out", 100, 100, tt.slippageBps, 0, 100, 200)
			if err != nil {
				t.Fatalf("NewOrder() error = %v", err)
			}

			minimum, err := order.MinimumUserOutput(50)
			if err != nil {
				t.Fatalf("MinimumUserOutput() error = %v", err)
			}

			if minimum != tt.minimum {
				t.Fatalf("MinimumUserOutput(50) = %d, want %d", minimum, tt.minimum)
			}

			err = order.ApplyFill(50, tt.belowMinimum, 101)
			assertModelError(t, err, ErrSlippageExceeded)

			if order.FilledInput() != 0 || order.GrossOutput() != 0 {
				t.Fatalf("rejected fill changed accounting: filled %d, gross output %d", order.FilledInput(), order.GrossOutput())
			}

			if err := order.ApplyFill(50, tt.minimum, 101); err != nil {
				t.Fatalf("ApplyFill() at minimum output %d error = %v", tt.minimum, err)
			}

			if order.FilledInput() != 50 || order.GrossOutput() != tt.minimum {
				t.Fatalf("accepted fill accounting = (%d, %d), want (50, %d)", order.FilledInput(), order.GrossOutput(), tt.minimum)
			}
		})
	}
}

func TestMinimumUserOutputRejectsInvalidFillAmounts(t *testing.T) {
	order := newModelTestOrder(t, 20, 1, 0)
	tests := []struct {
		name      string
		fillInput int64
	}{
		{name: "zero input", fillInput: 0},
		{name: "negative input", fillInput: -1},
		{name: "input exceeds remaining principal", fillInput: 21},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := order.MinimumUserOutput(tt.fillInput)
			assertModelError(t, err, ErrInvalidFillAmount)
		})
	}
}

func TestRejectedFillsPreservePriorAccounting(t *testing.T) {
	order := newModelTestOrder(t, 20, 1, 0)
	if err := order.ApplyFill(5, 1, 101); err != nil {
		t.Fatalf("initial ApplyFill() error = %v", err)
	}

	tests := []struct {
		name          string
		fillInput     int64
		poolOutput    int64
		expectedError error
	}{
		{name: "zero input", fillInput: 0, poolOutput: 1, expectedError: ErrInvalidFillAmount},
		{name: "negative input", fillInput: -1, poolOutput: 1, expectedError: ErrInvalidFillAmount},
		{name: "input exceeds remaining principal", fillInput: 16, poolOutput: 1, expectedError: ErrInvalidFillAmount},
		{name: "zero output", fillInput: 1, poolOutput: 0, expectedError: ErrInsufficientOutput},
		{name: "negative output", fillInput: 1, poolOutput: -1, expectedError: ErrInsufficientOutput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			before := order.Clone()
			err := order.ApplyFill(tt.fillInput, tt.poolOutput, 102)
			assertModelError(t, err, tt.expectedError)
			assertOrderAccounting(t, order, before)
		})
	}
}

func TestRefundConservesPrincipalAfterSplitFills(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", 23, 10, 0, 50, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	for _, fill := range []struct {
		input  int64
		output int64
	}{
		{input: 4, output: 2},
		{input: 7, output: 4},
	} {
		if err := order.ApplyFill(fill.input, fill.output, 101); err != nil {
			t.Fatalf("ApplyFill(%d, %d) error = %v", fill.input, fill.output, err)
		}
	}

	refund := order.RefundInput()
	if refund != 12 {
		t.Fatalf("RefundInput() = %d, want 12", refund)
	}

	if order.FilledInput()+order.RefundedInput() != 23 || order.RemainingInput() != 0 {
		t.Fatalf("principal accounting = (filled %d, refunded %d, remaining %d), want (11, 12, 0)", order.FilledInput(), order.RefundedInput(), order.RemainingInput())
	}

	if secondRefund := order.RefundInput(); secondRefund != 0 {
		t.Fatalf("second RefundInput() = %d, want 0", secondRefund)
	}
}

func TestCumulativeExecutionFeeAcrossSplitFills(t *testing.T) {
	order := newModelTestOrder(t, 20, 1, 0)

	if err := order.ApplyFill(10, 100, 101); err != nil {
		t.Fatalf("first ApplyFill() error = %v", err)
	}

	if order.ExecutionFee() != 0 {
		t.Fatalf("first cumulative execution fee = %d, want 0", order.ExecutionFee())
	}

	if err := order.ApplyFill(10, 100, 102); err != nil {
		t.Fatalf("second ApplyFill() error = %v", err)
	}

	if order.FilledInput() != 20 || order.GrossOutput() != 200 || order.ExecutionFee() != 1 {
		t.Fatalf("accounting = (filled %d, gross %d, execution fee %d), want (20, 200, 1)", order.FilledInput(), order.GrossOutput(), order.ExecutionFee())
	}

	if order.RemainingInput() != 0 {
		t.Fatalf("remaining input = %d, want 0", order.RemainingInput())
	}
}

func TestGetMinimumOutputIncludesIncrementalExecutionFee(t *testing.T) {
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

	if firstMinimum-order.ExecutionFee() != minimumUserOutput {
		t.Fatalf("first user output = %d, want %d", firstMinimum-order.ExecutionFee(), minimumUserOutput)
	}

	executionFeeBefore := order.ExecutionFee()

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

	incrementalExecutionFee := order.ExecutionFee() - executionFeeBefore
	if secondMinimum-incrementalExecutionFee != minimumUserOutput {
		t.Fatalf("second user output = %d, want %d", secondMinimum-incrementalExecutionFee, minimumUserOutput)
	}

	if order.GrossOutput() != 994 || order.ExecutionFee() != 4 {
		t.Fatalf("cumulative gross/execution fee = (%d, %d), want (994, 4)", order.GrossOutput(), order.ExecutionFee())
	}
}

func TestRejectedFillLeavesAccountingUnchanged(t *testing.T) {
	order := newModelTestOrder(t, 1_000, 1_000, 0)
	if err := order.ApplyFill(500, 503, 101); err != nil {
		t.Fatalf("initial ApplyFill() error = %v", err)
	}

	before := order.Clone()

	err := order.ApplyFill(500, 500, 102)
	assertModelError(t, err, ErrSlippageExceeded)
	assertOrderAccounting(t, order, before)
}

func TestCumulativeOutputOverflowLeavesAccountingUnchanged(t *testing.T) {
	order := newModelTestOrder(t, 2, 1, 0)
	if err := order.ApplyFill(1, math.MaxInt64, 101); err != nil {
		t.Fatalf("initial ApplyFill() error = %v", err)
	}

	before := order.Clone()

	err := order.ApplyFill(1, 1, 102)
	assertModelError(t, err, ErrAmountOverflow)
	assertOrderAccounting(t, order, before)
}

func TestGetMinimumOutputRejectsGrossRequirementAboveTransferLimit(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", 1, math.MaxInt64, 0, 50, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	_, err = order.GetMinimumOutput(1)
	assertModelError(t, err, ErrAmountOverflow)
}

func TestGetMinimumOutputWithZeroOwnerMinimum(t *testing.T) {
	tests := []struct {
		name             string
		executionFeeRate int64
		priorGross       int64
		wantOverflow     bool
	}{
		{name: "fresh without fee"},
		{name: "fresh with fee", executionFeeRate: MaxExecutionFeeRate},
		{name: "after partial fill", executionFeeRate: MaxExecutionFeeRate, priorGross: 10},
		{name: "at fee rounding boundary", executionFeeRate: MaxExecutionFeeRate, priorGross: 9},
		{name: "last available gross unit", executionFeeRate: MaxExecutionFeeRate, priorGross: math.MaxInt64 - 1},
		{name: "gross capacity exhausted", executionFeeRate: MaxExecutionFeeRate, priorGross: math.MaxInt64, wantOverflow: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			order, err := NewOrder(1, address("g1owner"), "in", "out", 2, 1, BpsDenominator, tt.executionFeeRate, 100, 200)
			if err != nil {
				t.Fatalf("NewOrder() error = %v", err)
			}

			if tt.priorGross > 0 {
				if err := order.ApplyFill(1, tt.priorGross, 101); err != nil {
					t.Fatalf("initial ApplyFill() error = %v", err)
				}
			}

			before := order.Clone()
			minimum, err := order.GetMinimumOutput(1)
			assertOrderAccounting(t, order, before)

			if tt.wantOverflow {
				assertModelError(t, err, ErrAmountOverflow)

				if minimum != 0 {
					t.Fatalf("GetMinimumOutput(1) = %d, want 0 on overflow", minimum)
				}

				assertModelError(t, order.ApplyFill(1, 1, 102), ErrAmountOverflow)
				assertOrderAccounting(t, order, before)

				return
			}

			if err != nil || minimum != 1 {
				t.Fatalf("GetMinimumOutput(1) = (%d, %v), want (1, nil)", minimum, err)
			}

			below := order.Clone()
			assertModelError(t, below.ApplyFill(1, minimum-1, 102), ErrInsufficientOutput)
			assertOrderAccounting(t, below, before)

			if err := order.ApplyFill(1, minimum, 102); err != nil {
				t.Fatalf("ApplyFill at quoted minimum error = %v", err)
			}

			if order.GrossOutput() != before.GrossOutput()+1 || order.FilledInput() != before.FilledInput()+1 {
				t.Fatalf("fill did not account for the quoted minimum")
			}
		})
	}
}

func TestOrderStatusUsesExplicitTimeAndDeadlinePrecedence(t *testing.T) {
	order := newModelTestOrder(t, 10, 1, 0)
	if got := order.Status(3_699); got != OrderStatusOpen {
		t.Fatalf("Status before fill = %s, want %s", got, OrderStatusOpen)
	}

	if !order.IsActive(3_699) || order.IsActive(3_700) || !order.IsExpired(3_700) {
		t.Fatalf("active/expired state does not match explicit deadline boundary")
	}

	if err := order.ApplyFill(2, 1, 3_699); err != nil {
		t.Fatalf("ApplyFill() before expiry error = %v", err)
	}

	if got := order.Status(3_699); got != OrderStatusPartiallyFilled {
		t.Fatalf("Status after partial fill = %s, want %s", got, OrderStatusPartiallyFilled)
	}

	if got := order.Status(3_700); got != OrderStatusExpired {
		t.Fatalf("Status at expiry = %s, want %s", got, OrderStatusExpired)
	}

	before := order.Clone()
	err := order.ApplyFill(1, 1, 3_700)
	assertModelError(t, err, ErrOrderExpired)
	assertOrderAccounting(t, order, before)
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

func TestApplyFillRejectsExhaustedInput(t *testing.T) {
	filledOrder := newModelTestOrder(t, 10, 1, 0)
	if err := filledOrder.ApplyFill(10, 10, 101); err != nil {
		t.Fatalf("initial full ApplyFill() error = %v", err)
	}

	before := filledOrder.Clone()
	err := filledOrder.ApplyFill(1, 1, 102)
	assertModelError(t, err, ErrOrderNotActive)
	assertOrderAccounting(t, filledOrder, before)

	refundedOrder := newModelTestOrder(t, 10, 1, 0)
	if refund := refundedOrder.RefundInput(); refund != 10 {
		t.Fatalf("RefundInput() = %d, want 10", refund)
	}

	before = refundedOrder.Clone()
	err = refundedOrder.ApplyFill(1, 1, 102)
	assertModelError(t, err, ErrOrderNotActive)
	assertOrderAccounting(t, refundedOrder, before)
}

func TestOrderCloneAccountingIsIsolated(t *testing.T) {
	order := newModelTestOrder(t, 20, 1, 0)
	clone := order.Clone()

	if err := clone.ApplyFill(5, 200, 101); err != nil {
		t.Fatalf("clone ApplyFill() error = %v", err)
	}

	if refund := clone.RefundInput(); refund != 15 {
		t.Fatalf("clone RefundInput() = %d, want 15", refund)
	}

	if clone.FilledInput() != 5 || clone.RefundedInput() != 15 || clone.RemainingInput() != 0 || clone.GrossOutput() != 200 || clone.ExecutionFee() != 1 {
		t.Fatalf("clone accounting = (filled %d, refunded %d, remaining %d, gross %d, execution fee %d), want (5, 15, 0, 200, 1)", clone.FilledInput(), clone.RefundedInput(), clone.RemainingInput(), clone.GrossOutput(), clone.ExecutionFee())
	}

	if order.FilledInput() != 0 || order.RefundedInput() != 0 || order.RemainingInput() != 20 || order.GrossOutput() != 0 || order.ExecutionFee() != 0 {
		t.Fatalf("original accounting changed after clone mutation")
	}
}

func TestMaximumExecutionFeeRateMinimumOutputBoundary(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", 500, 500, 0, MaxExecutionFeeRate, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	minimum, err := order.GetMinimumOutput(500)
	if err != nil {
		t.Fatalf("GetMinimumOutput(500) error = %v", err)
	}

	if minimum != 555 {
		t.Fatalf("GetMinimumOutput(500) = %d, want 555", minimum)
	}

	before := order.Clone()
	err = order.ApplyFill(500, 554, 199)
	assertModelError(t, err, ErrSlippageExceeded)
	assertOrderAccounting(t, order, before)

	if err := order.ApplyFill(500, 555, 199); err != nil {
		t.Fatalf("ApplyFill(500, 555) error = %v", err)
	}

	if order.FilledInput() != 500 || order.RemainingInput() != 0 || order.RefundedInput() != 0 ||
		order.GrossOutput() != 555 || order.ExecutionFee() != 55 {
		t.Fatalf("accounting = (filled %d, remaining %d, refunded %d, gross %d, execution fee %d), want (500, 0, 0, 555, 55)",
			order.FilledInput(), order.RemainingInput(), order.RefundedInput(), order.GrossOutput(), order.ExecutionFee())
	}

	ownerNet := order.GrossOutput() - order.ExecutionFee()
	if ownerNet != 500 {
		t.Fatalf("owner-net output = %d, want 500", ownerNet)
	}
}

func TestApplyMaximumInt64OrderFill(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", math.MaxInt64, math.MaxInt64, 0, 0, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	if err := order.ApplyFill(math.MaxInt64, math.MaxInt64, 199); err != nil {
		t.Fatalf("ApplyFill(MaxInt64, MaxInt64) error = %v", err)
	}

	if order.FilledInput() != math.MaxInt64 || order.RemainingInput() != 0 || order.RefundedInput() != 0 ||
		order.GrossOutput() != math.MaxInt64 || order.ExecutionFee() != 0 {
		t.Fatalf("accounting = (filled %d, remaining %d, refunded %d, gross %d, execution fee %d), want (MaxInt64, 0, 0, MaxInt64, 0)",
			order.FilledInput(), order.RemainingInput(), order.RefundedInput(), order.GrossOutput(), order.ExecutionFee())
	}
}

func TestGetMinimumOutputUsesRemainingPrincipal(t *testing.T) {
	order, err := NewOrder(1, address("g1owner"), "in", "out", 20, 20, 0, 0, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder() error = %v", err)
	}

	if err := order.ApplyFill(5, 5, 101); err != nil {
		t.Fatalf("initial ApplyFill(5, 5) error = %v", err)
	}

	before := order.Clone()

	minimum, err := order.GetMinimumOutput(15)
	if err != nil {
		t.Fatalf("GetMinimumOutput(15) error = %v", err)
	}

	if minimum != 15 {
		t.Fatalf("GetMinimumOutput(15) = %d, want 15", minimum)
	}

	assertOrderAccounting(t, order, before)

	for _, fillInput := range []int64{16, 0, -1} {
		minimum, err := order.GetMinimumOutput(fillInput)
		assertModelError(t, err, ErrInvalidFillAmount)

		if minimum != 0 {
			t.Fatalf("GetMinimumOutput(%d) = %d, want 0", fillInput, minimum)
		}

		assertOrderAccounting(t, order, before)
	}
}

func newModelTestOrder(t *testing.T, makingAmount, takingAmount, slippageBps int64) *Order {
	t.Helper()

	order, err := NewOrder(
		1,
		address("g1owner"),
		"gno.land/r/factory.ALPHA",
		"gno.land/r/factory.BETA",
		makingAmount,
		takingAmount,
		slippageBps,
		50,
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

func assertOrderAccounting(t *testing.T, order, before *Order) {
	t.Helper()

	if order.ID() != before.ID() || order.Owner() != before.Owner() || order.TokenIn() != before.TokenIn() || order.TokenOut() != before.TokenOut() ||
		order.MakingAmount() != before.MakingAmount() || order.TakingAmount() != before.TakingAmount() || order.SlippageBps() != before.SlippageBps() ||
		order.ExecutionFeeRate() != before.ExecutionFeeRate() || order.CreatedAt() != before.CreatedAt() || order.ExpiresAt() != before.ExpiresAt() {
		t.Fatalf("immutable order terms changed")
	}

	if order.FilledInput() != before.FilledInput() || order.RefundedInput() != before.RefundedInput() || order.RemainingInput() != before.RemainingInput() || order.GrossOutput() != before.GrossOutput() || order.ExecutionFee() != before.ExecutionFee() {
		t.Fatalf("accounting changed: got (filled %d, refunded %d, remaining %d, gross %d, execution fee %d), want (filled %d, refunded %d, remaining %d, gross %d, execution fee %d)", order.FilledInput(), order.RefundedInput(), order.RemainingInput(), order.GrossOutput(), order.ExecutionFee(), before.FilledInput(), before.RefundedInput(), before.RemainingInput(), before.GrossOutput(), before.ExecutionFee())
	}
}

func TestOrderCloneCopiesEveryField(t *testing.T) {
	order, err := NewOrder(7, address("g1owner"), "in", "out", 1_000_000, 500_000, 25, 15, 100, 200)
	if err != nil {
		t.Fatalf("NewOrder: %v", err)
	}

	// Every field ends up nonzero, so leaving any of them out of Clone is visible.
	if err := order.ApplyFill(400_000, 300_000, 150); err != nil {
		t.Fatalf("ApplyFill: %v", err)
	}

	order.RefundInput()

	if order.ExecutionFee() == 0 {
		t.Fatal("test order has no execution fee")
	}

	clone := order.Clone()

	// Struct equality compares every field, so a field left out of Clone fails here.
	if *clone != *order {
		t.Fatalf("clone %+v differs from order %+v", *clone, *order)
	}

	if err := clone.ApplyFill(1, 1, 150); err == nil {
		t.Fatal("ApplyFill on the refunded clone succeeded")
	}

	clone.filledInput = 0
	clone.refundedInput = 0

	if order.FilledInput() != 400_000 || order.RefundedInput() != 600_000 {
		t.Fatalf("changing the clone changed the order: filled %d, refunded %d", order.FilledInput(), order.RefundedInput())
	}
}
