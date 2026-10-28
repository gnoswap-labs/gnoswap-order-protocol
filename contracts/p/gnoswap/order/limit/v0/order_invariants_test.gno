package limit

import (
	"testing"

	testutils "gno.land/p/nt/testutils/v0"
)

func TestInvariantPrincipalConservationAcrossBoundedPartitions(t *testing.T) {
	for total := int64(1); total <= 12; total++ {
		for firstFill := int64(0); firstFill <= total; firstFill++ {
			for secondFill := int64(0); secondFill <= total-firstFill; secondFill++ {
				order := newOrderInvariantCase(t, total, total, 0, 0, 0)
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

func TestInvariantFeePartitionIndependenceAtEqualGrossOutput(t *testing.T) {
	for totalGross := int64(2); totalGross <= 24; totalGross++ {
		for _, feeBps := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, feeBps)
			for firstGross := int64(2); firstGross <= totalGross-2; firstGross++ {
				assertInvariantFeePartition(t, totalGross, feeBps, baseline, []int64{firstGross, totalGross - firstGross})
			}
		}
	}

	for totalGross := int64(6); totalGross <= 12; totalGross++ {
		for _, feeBps := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, feeBps)
			for firstGross := int64(2); firstGross <= totalGross-4; firstGross++ {
				for secondGross := int64(2); secondGross <= totalGross-firstGross-2; secondGross++ {
					thirdGross := totalGross - firstGross - secondGross
					assertInvariantFeePartition(t, totalGross, feeBps, baseline, []int64{firstGross, secondGross, thirdGross})
				}
			}
		}
	}

	for _, totalGross := range []int64{198, 199, 200, 201, 204, 205, 206, 399, 400, 401, 9_998, 9_999, 10_000, 10_001} {
		for _, feeBps := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, feeBps)

			previousCut := int64(0)
			for _, firstGross := range []int64{2, 3, totalGross / 2, totalGross - 3, totalGross - 2} {
				if firstGross <= previousCut || firstGross > totalGross-2 {
					continue
				}

				previousCut = firstGross
				assertInvariantFeePartition(t, totalGross, feeBps, baseline, []int64{firstGross, totalGross - firstGross})
			}
		}
	}
}

func TestInvariantMinimumGrossOutputIsSufficientAndMinimal(t *testing.T) {
	for makingAmount := int64(1); makingAmount <= 6; makingAmount++ {
		for takingAmount := int64(1); takingAmount <= 6; takingAmount++ {
			for _, slippageBps := range []int64{0, 1, 1_000} {
				for _, feeBps := range []int64{0, 1, 49, 50} {
					order := newOrderInvariantCase(t, makingAmount, takingAmount, slippageBps, feeBps, 0)
					for fillInput := int64(1); fillInput <= makingAmount; fillInput++ {
						assertInvariantMinimumOutput(t, order, fillInput, 101)
					}
				}
			}
		}
	}
}

func TestInvariantMinimumOutputIncludesPriorFeeRoundingCarry(t *testing.T) {
	for _, feeBps := range []int64{0, 1, 49, 50} {
		for _, priorGross := range []int64{2, 3, 99, 100, 101, 198, 199, 200, 203, 204, 205, 9_998, 9_999, 10_000, 10_001} {
			for _, slippageBps := range []int64{0, 1, 1_000} {
				order := newOrderInvariantCase(t, 2, 4, slippageBps, feeBps, 0)
				if err := order.ApplyFill(1, priorGross, 101); err != nil {
					t.Fatalf("prior ApplyFill(1, %d) with fee %d error = %v", priorGross, feeBps, err)
				}

				assertInvariantMinimumOutput(t, order, 1, 102)
			}
		}
	}
}

func newOrderInvariantCase(t *testing.T, makingAmount, takingAmount, slippageBps, feeBps, expiresAt int64) *Order {
	t.Helper()

	order, err := NewOrder(1, testutils.TestAddress("owner"), "in", "out", makingAmount, takingAmount, slippageBps, feeBps, 100, expiresAt)
	if err != nil {
		t.Fatalf("NewOrder(%d, %d, %d, %d) error = %v", makingAmount, takingAmount, slippageBps, feeBps, err)
	}

	return order
}

func newFilledInvariantOrder(t *testing.T, totalGross, feeBps int64) *Order {
	t.Helper()

	order := newOrderInvariantCase(t, totalGross, 1, 0, feeBps, 0)
	if err := order.ApplyFill(totalGross, totalGross, 101); err != nil {
		t.Fatalf("baseline ApplyFill(%d, %d) error = %v", totalGross, totalGross, err)
	}

	return order
}

func assertInvariantFeePartition(t *testing.T, totalGross, feeBps int64, baseline *Order, parts []int64) {
	t.Helper()
	// Each part is at least two output units: a fee-rounding carry may consume
	// one unit, but every accepted fill must still deliver positive owner output.
	partitioned := newOrderInvariantCase(t, totalGross, 1, 0, feeBps, 0)

	var cumulativeGross int64

	for index, part := range parts {
		if part < 2 {
			t.Fatalf("accepted gross partition must retain positive owner output: part %d", part)
		}

		if err := partitioned.ApplyFill(part, part, int64(101+index)); err != nil {
			t.Fatalf("partitioned ApplyFill(%d, %d) with fee %d error = %v", part, part, feeBps, err)
		}

		cumulativeGross += part

		wantCumulativeFee := orderInvariantFee(cumulativeGross, feeBps)
		if partitioned.GrossOutput() != cumulativeGross || partitioned.ExecutionFee() != wantCumulativeFee {
			t.Fatalf("after equal-gross partition %d/%d: gross/fee = (%d, %d), want (%d, %d)", cumulativeGross, totalGross, partitioned.GrossOutput(), partitioned.ExecutionFee(), cumulativeGross, wantCumulativeFee)
		}
	}

	if cumulativeGross != totalGross {
		t.Fatalf("gross partitions sum to %d, want %d", cumulativeGross, totalGross)
	}

	wantTotalFee := orderInvariantFee(totalGross, feeBps)
	if partitioned.FilledInput() != totalGross || baseline.GrossOutput() != totalGross ||
		partitioned.GrossOutput() != baseline.GrossOutput() || partitioned.ExecutionFee() != wantTotalFee ||
		partitioned.ExecutionFee() != baseline.ExecutionFee() {
		t.Fatalf("equal cumulative gross %d with fee %d bps yielded partition fee %d, baseline fee %d; independent total fee %d", totalGross, feeBps, partitioned.ExecutionFee(), baseline.ExecutionFee(), wantTotalFee)
	}
}

func assertInvariantMinimumOutput(t *testing.T, order *Order, fillInput, now int64) {
	t.Helper()

	before := order.Clone()
	minimumUserOutput := orderInvariantMinimumUserOutput(order.MakingAmount(), order.TakingAmount(), order.SlippageBps(), fillInput)

	wantRouterOutput := orderInvariantBruteMinimumOutput(order.GrossOutput(), order.ExecutionFee(), order.ExecutionFeeBps(), minimumUserOutput)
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
	if orderInvariantOwnerNet(order.GrossOutput(), order.ExecutionFee(), oneLess, order.ExecutionFeeBps()) >= minimumUserOutput {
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

	feeDelta := accepted.ExecutionFee() - before.ExecutionFee()
	if gotRouterOutput-feeDelta < minimumUserOutput {
		t.Fatalf("minimum output %d minus incremental fee %d = %d, below owner minimum %d", gotRouterOutput, feeDelta, gotRouterOutput-feeDelta, minimumUserOutput)
	}

	if accepted.GrossOutput() != before.GrossOutput()+gotRouterOutput ||
		accepted.ExecutionFee() != orderInvariantFee(accepted.GrossOutput(), order.ExecutionFeeBps()) {
		t.Fatalf("accepted minimum output accounting = (gross %d, fee %d), want cumulative gross %d and its independent fee", accepted.GrossOutput(), accepted.ExecutionFee(), before.GrossOutput()+gotRouterOutput)
	}
}

func orderInvariantMinimumUserOutput(makingAmount, takingAmount, slippageBps, fillInput int64) int64 {
	numerator := takingAmount * fillInput * (BpsDenominator - slippageBps)
	denominator := makingAmount * BpsDenominator

	return (numerator + denominator - 1) / denominator
}

func orderInvariantFee(grossOutput, feeBps int64) int64 {
	return grossOutput * feeBps / BpsDenominator
}

func orderInvariantOwnerNet(priorGross, priorFee, routerOutput, feeBps int64) int64 {
	newFee := orderInvariantFee(priorGross+routerOutput, feeBps)
	return routerOutput - (newFee - priorFee)
}

func orderInvariantBruteMinimumOutput(priorGross, priorFee, feeBps, minimumUserOutput int64) int64 {
	for routerOutput := int64(1); routerOutput <= 1_000; routerOutput++ {
		if orderInvariantOwnerNet(priorGross, priorFee, routerOutput, feeBps) >= minimumUserOutput {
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
