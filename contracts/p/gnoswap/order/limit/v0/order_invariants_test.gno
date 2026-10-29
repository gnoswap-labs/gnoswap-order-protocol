package limit

import (
	"testing"

	testutils "gno.land/p/nt/testutils/v0"
)

func TestInvariantPrincipalConservationAcrossBoundedPartitions(t *testing.T) {
	for total := int64(1); total <= 12; total++ {
		for firstFill := int64(0); firstFill <= total; firstFill++ {
			for secondFill := int64(0); secondFill <= total-firstFill; secondFill++ {
				order := newOrderInvariantCase(t, total, total, 0, 0, 200)
				if firstFill > 0 {
					if err := order.ApplyFill(firstFill, firstFill, 101); err != nil {
						t.Fatalf("first ApplyFill(%d, %d) error = %v", firstFill, firstFill, err)
					}
				}

				if secondFill > 0 {
					if err := order.ApplyFill(secondFill, secondFill, 102); err != nil {
						t.Fatalf("second ApplyFill(%d, %d) error = %v", secondFill, secondFill, err)
					}
				}

				wantRefund := total - firstFill - secondFill
				if refund := order.RefundInput(); refund != wantRefund {
					t.Fatalf("RefundInput() for principal %d and fills (%d, %d) = %d, want %d", total, firstFill, secondFill, refund, wantRefund)
				}

				if order.FilledInput() != firstFill+secondFill || order.RefundedInput() != wantRefund ||
					order.FilledInput()+order.RefundedInput() != total || order.RemainingInput() != 0 {
					t.Fatalf("principal %d accounting after fills (%d, %d) = (filled %d, refunded %d, remaining %d)", total, firstFill, secondFill, order.FilledInput(), order.RefundedInput(), order.RemainingInput())
				}

				if refund := order.RefundInput(); refund != 0 {
					t.Fatalf("second RefundInput() for principal %d = %d, want 0", total, refund)
				}

				before := order.Clone()
				assertInvariantRejectedFill(t, order, 1, 1, 103, ErrOrderNotActive, before)
			}
		}
	}
}

func TestInvariantRejectedFillsPreserveExactAccounting(t *testing.T) {
	for makingAmount := int64(4); makingAmount <= 8; makingAmount++ {
		for priorFill := int64(1); priorFill <= makingAmount-2; priorFill++ {
			for _, slippageBps := range []int64{0, 1, 1_000} {
				order := newOrderInvariantCase(t, makingAmount, makingAmount, slippageBps, 0, 200)
				if err := order.ApplyFill(priorFill, priorFill, 199); err != nil {
					t.Fatalf("prior ApplyFill(%d, %d) error = %v", priorFill, priorFill, err)
				}

				remaining := order.RemainingInput()
				assertInvariantRejectedFill(t, order, 0, 1, 199, ErrInvalidFillAmount, order.Clone())
				assertInvariantRejectedFill(t, order, remaining+1, 1, 199, ErrInvalidFillAmount, order.Clone())
				assertInvariantRejectedFill(t, order, 1, 0, 199, ErrInsufficientOutput, order.Clone())

				belowMinimum := orderInvariantMinimumUserOutput(makingAmount, makingAmount, slippageBps, remaining) - 1
				if belowMinimum <= 0 {
					t.Fatalf("test domain produced non-positive below-minimum output %d", belowMinimum)
				}

				assertInvariantRejectedFill(t, order, remaining, belowMinimum, 199, ErrSlippageExceeded, order.Clone())
				assertInvariantRejectedFill(t, order, 1, 1, 200, ErrOrderExpired, order.Clone())
			}
		}
	}
}

func TestInvariantExecutionFeePartitionIndependenceAtEqualGrossOutput(t *testing.T) {
	for totalGross := int64(2); totalGross <= 24; totalGross++ {
		for _, executionFeeRate := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, executionFeeRate)
			for firstGross := int64(2); firstGross <= totalGross-2; firstGross++ {
				assertInvariantExecutionFeePartition(t, totalGross, executionFeeRate, baseline, []int64{firstGross, totalGross - firstGross})
			}
		}
	}

	for totalGross := int64(6); totalGross <= 12; totalGross++ {
		for _, executionFeeRate := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, executionFeeRate)
			for firstGross := int64(2); firstGross <= totalGross-4; firstGross++ {
				for secondGross := int64(2); secondGross <= totalGross-firstGross-2; secondGross++ {
					thirdGross := totalGross - firstGross - secondGross
					assertInvariantExecutionFeePartition(t, totalGross, executionFeeRate, baseline, []int64{firstGross, secondGross, thirdGross})
				}
			}
		}
	}

	for _, totalGross := range []int64{198, 199, 200, 201, 204, 205, 206, 399, 400, 401, 9_998, 9_999, 10_000, 10_001} {
		for _, executionFeeRate := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, executionFeeRate)

			previousCut := int64(0)
			for _, firstGross := range []int64{2, 3, totalGross / 2, totalGross - 3, totalGross - 2} {
				if firstGross <= previousCut || firstGross > totalGross-2 {
					continue
				}

				previousCut = firstGross
				assertInvariantExecutionFeePartition(t, totalGross, executionFeeRate, baseline, []int64{firstGross, totalGross - firstGross})
			}
		}
	}
}

func TestInvariantMinimumGrossOutputIsSufficientAndMinimal(t *testing.T) {
	for makingAmount := int64(1); makingAmount <= 6; makingAmount++ {
		for takingAmount := int64(1); takingAmount <= 6; takingAmount++ {
			for _, slippageBps := range []int64{0, 1, 1_000} {
				for _, executionFeeRate := range []int64{0, 1, 49, 50} {
					order := newOrderInvariantCase(t, makingAmount, takingAmount, slippageBps, executionFeeRate, 200)
					for fillInput := int64(1); fillInput <= makingAmount; fillInput++ {
						assertInvariantMinimumOutput(t, order, fillInput, 101)
					}
				}
			}
		}
	}
}

func TestInvariantMinimumOutputIncludesPriorExecutionFeeRoundingCarry(t *testing.T) {
	for _, executionFeeRate := range []int64{0, 1, 49, 50} {
		for _, priorGross := range []int64{2, 3, 99, 100, 101, 198, 199, 200, 203, 204, 205, 9_998, 9_999, 10_000, 10_001} {
			for _, slippageBps := range []int64{0, 1, 1_000} {
				order := newOrderInvariantCase(t, 2, 4, slippageBps, executionFeeRate, 200)
				if err := order.ApplyFill(1, priorGross, 101); err != nil {
					t.Fatalf("prior ApplyFill(1, %d) with execution fee rate %d error = %v", priorGross, executionFeeRate, err)
				}

				assertInvariantMinimumOutput(t, order, 1, 102)
			}
		}
	}
}

func newOrderInvariantCase(t *testing.T, makingAmount, takingAmount, slippageBps, executionFeeRate, expiresAt int64) *Order {
	t.Helper()

	order, err := NewOrder(1, testutils.TestAddress("owner"), "in", "out", makingAmount, takingAmount, slippageBps, executionFeeRate, 100, expiresAt)
	if err != nil {
		t.Fatalf("NewOrder(%d, %d, %d, %d) error = %v", makingAmount, takingAmount, slippageBps, executionFeeRate, err)
	}

	return order
}

func newFilledInvariantOrder(t *testing.T, totalGross, executionFeeRate int64) *Order {
	t.Helper()

	order := newOrderInvariantCase(t, totalGross, 1, 0, executionFeeRate, 200)
	if err := order.ApplyFill(totalGross, totalGross, 101); err != nil {
		t.Fatalf("baseline ApplyFill(%d, %d) error = %v", totalGross, totalGross, err)
	}

	return order
}

func assertInvariantExecutionFeePartition(t *testing.T, totalGross, executionFeeRate int64, baseline *Order, parts []int64) {
	t.Helper()
	// Each part is at least two output units: an execution-fee-rounding carry may consume
	// one unit, but every accepted fill must still deliver positive owner output.
	partitioned := newOrderInvariantCase(t, totalGross, 1, 0, executionFeeRate, 200)

	var cumulativeGross int64

	for index, part := range parts {
		if part < 2 {
			t.Fatalf("accepted gross partition must retain positive owner output: part %d", part)
		}

		if err := partitioned.ApplyFill(part, part, int64(101+index)); err != nil {
			t.Fatalf("partitioned ApplyFill(%d, %d) with execution fee rate %d error = %v", part, part, executionFeeRate, err)
		}

		cumulativeGross += part

		wantCumulativeExecutionFee := orderInvariantExecutionFee(cumulativeGross, executionFeeRate)
		if partitioned.GrossOutput() != cumulativeGross || partitioned.ExecutionFee() != wantCumulativeExecutionFee {
			t.Fatalf("after equal-gross partition %d/%d: gross/execution fee = (%d, %d), want (%d, %d)", cumulativeGross, totalGross, partitioned.GrossOutput(), partitioned.ExecutionFee(), cumulativeGross, wantCumulativeExecutionFee)
		}
	}

	if cumulativeGross != totalGross {
		t.Fatalf("gross partitions sum to %d, want %d", cumulativeGross, totalGross)
	}

	wantTotalExecutionFee := orderInvariantExecutionFee(totalGross, executionFeeRate)
	if partitioned.FilledInput() != totalGross || baseline.GrossOutput() != totalGross ||
		partitioned.GrossOutput() != baseline.GrossOutput() || partitioned.ExecutionFee() != wantTotalExecutionFee ||
		partitioned.ExecutionFee() != baseline.ExecutionFee() {
		t.Fatalf("equal cumulative gross %d with execution fee rate %d yielded partition execution fee %d, baseline execution fee %d; independent total execution fee %d", totalGross, executionFeeRate, partitioned.ExecutionFee(), baseline.ExecutionFee(), wantTotalExecutionFee)
	}
}

func assertInvariantMinimumOutput(t *testing.T, order *Order, fillInput, now int64) {
	t.Helper()

	before := order.Clone()
	minimumUserOutput := orderInvariantMinimumUserOutput(order.MakingAmount(), order.TakingAmount(), order.SlippageBps(), fillInput)

	wantRouterOutput := orderInvariantBruteMinimumOutput(order.GrossOutput(), order.ExecutionFee(), order.ExecutionFeeRate(), minimumUserOutput)
	if wantRouterOutput <= 0 {
		t.Fatalf("independent minimum-output oracle found no positive output for fill %d", fillInput)
	}

	gotRouterOutput, err := order.GetMinimumOutput(fillInput)
	if err != nil {
		t.Fatalf("GetMinimumOutput(%d) error = %v", fillInput, err)
	}

	if gotRouterOutput != wantRouterOutput {
		t.Fatalf("GetMinimumOutput(%d) = %d, independent brute-force minimum = %d", fillInput, gotRouterOutput, wantRouterOutput)
	}

	oneLess := gotRouterOutput - 1
	if orderInvariantOwnerNet(order.GrossOutput(), order.ExecutionFee(), oneLess, order.ExecutionFeeRate()) >= minimumUserOutput {
		t.Fatalf("one-less output %d still meets owner minimum %d", oneLess, minimumUserOutput)
	}

	below := order.Clone()
	belowErr := below.ApplyFill(fillInput, oneLess, now)

	wantBelowError := ErrSlippageExceeded
	if oneLess == 0 {
		wantBelowError = ErrInsufficientOutput
	}

	assertModelError(t, belowErr, wantBelowError)
	assertOrderAccounting(t, below, before)

	accepted := order.Clone()
	if err := accepted.ApplyFill(fillInput, gotRouterOutput, now); err != nil {
		t.Fatalf("ApplyFill(%d, %d) at independent minimum error = %v", fillInput, gotRouterOutput, err)
	}

	executionFeeDelta := accepted.ExecutionFee() - before.ExecutionFee()
	if gotRouterOutput-executionFeeDelta < minimumUserOutput {
		t.Fatalf("minimum output %d minus incremental execution fee %d = %d, below owner minimum %d", gotRouterOutput, executionFeeDelta, gotRouterOutput-executionFeeDelta, minimumUserOutput)
	}

	if accepted.GrossOutput() != before.GrossOutput()+gotRouterOutput ||
		accepted.ExecutionFee() != orderInvariantExecutionFee(accepted.GrossOutput(), order.ExecutionFeeRate()) {
		t.Fatalf("accepted minimum output accounting = (gross %d, execution fee %d), want cumulative gross %d and its independent execution fee", accepted.GrossOutput(), accepted.ExecutionFee(), before.GrossOutput()+gotRouterOutput)
	}
}

func orderInvariantMinimumUserOutput(makingAmount, takingAmount, slippageBps, fillInput int64) int64 {
	numerator := takingAmount * fillInput * (BpsDenominator - slippageBps)
	denominator := makingAmount * BpsDenominator

	return (numerator + denominator - 1) / denominator
}

func orderInvariantExecutionFee(grossOutput, executionFeeRate int64) int64 {
	return grossOutput * executionFeeRate / BpsDenominator
}

func orderInvariantOwnerNet(priorGross, priorExecutionFee, routerOutput, executionFeeRate int64) int64 {
	newExecutionFee := orderInvariantExecutionFee(priorGross+routerOutput, executionFeeRate)
	return routerOutput - (newExecutionFee - priorExecutionFee)
}

func orderInvariantBruteMinimumOutput(priorGross, priorExecutionFee, executionFeeRate, minimumUserOutput int64) int64 {
	for routerOutput := int64(1); routerOutput <= 1_000; routerOutput++ {
		if orderInvariantOwnerNet(priorGross, priorExecutionFee, routerOutput, executionFeeRate) >= minimumUserOutput {
			return routerOutput
		}
	}

	return 0
}

func assertInvariantRejectedFill(t *testing.T, order *Order, fillInput, output, now int64, expected error, before *Order) {
	t.Helper()

	err := order.ApplyFill(fillInput, output, now)
	assertModelError(t, err, expected)
	assertOrderAccounting(t, order, before)
}
