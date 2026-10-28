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

func TestInvariantProtocolFeePartitionIndependenceAtEqualGrossOutput(t *testing.T) {
	for totalGross := int64(2); totalGross <= 24; totalGross++ {
		for _, protocolFeeRate := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, protocolFeeRate)
			for firstGross := int64(2); firstGross <= totalGross-2; firstGross++ {
				assertInvariantProtocolFeePartition(t, totalGross, protocolFeeRate, baseline, []int64{firstGross, totalGross - firstGross})
			}
		}
	}

	for totalGross := int64(6); totalGross <= 12; totalGross++ {
		for _, protocolFeeRate := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, protocolFeeRate)
			for firstGross := int64(2); firstGross <= totalGross-4; firstGross++ {
				for secondGross := int64(2); secondGross <= totalGross-firstGross-2; secondGross++ {
					thirdGross := totalGross - firstGross - secondGross
					assertInvariantProtocolFeePartition(t, totalGross, protocolFeeRate, baseline, []int64{firstGross, secondGross, thirdGross})
				}
			}
		}
	}

	for _, totalGross := range []int64{198, 199, 200, 201, 204, 205, 206, 399, 400, 401, 9_998, 9_999, 10_000, 10_001} {
		for _, protocolFeeRate := range []int64{0, 1, 49, 50} {
			baseline := newFilledInvariantOrder(t, totalGross, protocolFeeRate)

			previousCut := int64(0)
			for _, firstGross := range []int64{2, 3, totalGross / 2, totalGross - 3, totalGross - 2} {
				if firstGross <= previousCut || firstGross > totalGross-2 {
					continue
				}

				previousCut = firstGross
				assertInvariantProtocolFeePartition(t, totalGross, protocolFeeRate, baseline, []int64{firstGross, totalGross - firstGross})
			}
		}
	}
}

func TestInvariantMinimumGrossOutputIsSufficientAndMinimal(t *testing.T) {
	for makingAmount := int64(1); makingAmount <= 6; makingAmount++ {
		for takingAmount := int64(1); takingAmount <= 6; takingAmount++ {
			for _, slippageBps := range []int64{0, 1, 1_000} {
				for _, protocolFeeRate := range []int64{0, 1, 49, 50} {
					order := newOrderInvariantCase(t, makingAmount, takingAmount, slippageBps, protocolFeeRate, 0)
					for fillInput := int64(1); fillInput <= makingAmount; fillInput++ {
						assertInvariantMinimumOutput(t, order, fillInput, 101)
					}
				}
			}
		}
	}
}

func TestInvariantMinimumOutputIncludesPriorProtocolFeeRoundingCarry(t *testing.T) {
	for _, protocolFeeRate := range []int64{0, 1, 49, 50} {
		for _, priorGross := range []int64{2, 3, 99, 100, 101, 198, 199, 200, 203, 204, 205, 9_998, 9_999, 10_000, 10_001} {
			for _, slippageBps := range []int64{0, 1, 1_000} {
				order := newOrderInvariantCase(t, 2, 4, slippageBps, protocolFeeRate, 0)
				if err := order.ApplyFill(1, priorGross, 101); err != nil {
					t.Fatalf("prior ApplyFill(1, %d) with protocol fee rate %d error = %v", priorGross, protocolFeeRate, err)
				}

				assertInvariantMinimumOutput(t, order, 1, 102)
			}
		}
	}
}

func newOrderInvariantCase(t *testing.T, makingAmount, takingAmount, slippageBps, protocolFeeRate, expiresAt int64) *Order {
	t.Helper()

	order, err := NewOrder(1, testutils.TestAddress("owner"), "in", "out", makingAmount, takingAmount, slippageBps, protocolFeeRate, 100, expiresAt)
	if err != nil {
		t.Fatalf("NewOrder(%d, %d, %d, %d) error = %v", makingAmount, takingAmount, slippageBps, protocolFeeRate, err)
	}

	return order
}

func newFilledInvariantOrder(t *testing.T, totalGross, protocolFeeRate int64) *Order {
	t.Helper()

	order := newOrderInvariantCase(t, totalGross, 1, 0, protocolFeeRate, 0)
	if err := order.ApplyFill(totalGross, totalGross, 101); err != nil {
		t.Fatalf("baseline ApplyFill(%d, %d) error = %v", totalGross, totalGross, err)
	}

	return order
}

func assertInvariantProtocolFeePartition(t *testing.T, totalGross, protocolFeeRate int64, baseline *Order, parts []int64) {
	t.Helper()
	// Each part is at least two output units: a fee-rounding carry may consume
	// one unit, but every accepted fill must still deliver positive owner output.
	partitioned := newOrderInvariantCase(t, totalGross, 1, 0, protocolFeeRate, 0)

	var cumulativeGross int64

	for index, part := range parts {
		if part < 2 {
			t.Fatalf("accepted gross partition must retain positive owner output: part %d", part)
		}

		if err := partitioned.ApplyFill(part, part, int64(101+index)); err != nil {
			t.Fatalf("partitioned ApplyFill(%d, %d) with protocol fee rate %d error = %v", part, part, protocolFeeRate, err)
		}

		cumulativeGross += part

		wantCumulativeProtocolFee := orderInvariantProtocolFee(cumulativeGross, protocolFeeRate)
		if partitioned.GrossOutput() != cumulativeGross || partitioned.ProtocolFee() != wantCumulativeProtocolFee {
			t.Fatalf("after equal-gross partition %d/%d: gross/protocol fee = (%d, %d), want (%d, %d)", cumulativeGross, totalGross, partitioned.GrossOutput(), partitioned.ProtocolFee(), cumulativeGross, wantCumulativeProtocolFee)
		}
	}

	if cumulativeGross != totalGross {
		t.Fatalf("gross partitions sum to %d, want %d", cumulativeGross, totalGross)
	}

	wantTotalProtocolFee := orderInvariantProtocolFee(totalGross, protocolFeeRate)
	if partitioned.FilledInput() != totalGross || baseline.GrossOutput() != totalGross ||
		partitioned.GrossOutput() != baseline.GrossOutput() || partitioned.ProtocolFee() != wantTotalProtocolFee ||
		partitioned.ProtocolFee() != baseline.ProtocolFee() {
		t.Fatalf("equal cumulative gross %d with protocol fee rate %d yielded partition protocol fee %d, baseline protocol fee %d; independent total protocol fee %d", totalGross, protocolFeeRate, partitioned.ProtocolFee(), baseline.ProtocolFee(), wantTotalProtocolFee)
	}
}

func assertInvariantMinimumOutput(t *testing.T, order *Order, fillInput, now int64) {
	t.Helper()

	before := order.Clone()
	minimumUserOutput := orderInvariantMinimumUserOutput(order.MakingAmount(), order.TakingAmount(), order.SlippageBps(), fillInput)

	wantRouterOutput := orderInvariantBruteMinimumOutput(order.GrossOutput(), order.ProtocolFee(), order.ProtocolFeeRate(), minimumUserOutput)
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
	if orderInvariantOwnerNet(order.GrossOutput(), order.ProtocolFee(), oneLess, order.ProtocolFeeRate()) >= minimumUserOutput {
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

	protocolFeeDelta := accepted.ProtocolFee() - before.ProtocolFee()
	if gotRouterOutput-protocolFeeDelta < minimumUserOutput {
		t.Fatalf("minimum output %d minus incremental protocol fee %d = %d, below owner minimum %d", gotRouterOutput, protocolFeeDelta, gotRouterOutput-protocolFeeDelta, minimumUserOutput)
	}

	if accepted.GrossOutput() != before.GrossOutput()+gotRouterOutput ||
		accepted.ProtocolFee() != orderInvariantProtocolFee(accepted.GrossOutput(), order.ProtocolFeeRate()) {
		t.Fatalf("accepted minimum output accounting = (gross %d, protocol fee %d), want cumulative gross %d and its independent protocol fee", accepted.GrossOutput(), accepted.ProtocolFee(), before.GrossOutput()+gotRouterOutput)
	}
}

func orderInvariantMinimumUserOutput(makingAmount, takingAmount, slippageBps, fillInput int64) int64 {
	numerator := takingAmount * fillInput * (BpsDenominator - slippageBps)
	denominator := makingAmount * BpsDenominator

	return (numerator + denominator - 1) / denominator
}

func orderInvariantProtocolFee(grossOutput, protocolFeeRate int64) int64 {
	return grossOutput * protocolFeeRate / BpsDenominator
}

func orderInvariantOwnerNet(priorGross, priorProtocolFee, routerOutput, protocolFeeRate int64) int64 {
	newProtocolFee := orderInvariantProtocolFee(priorGross+routerOutput, protocolFeeRate)
	return routerOutput - (newProtocolFee - priorProtocolFee)
}

func orderInvariantBruteMinimumOutput(priorGross, priorProtocolFee, protocolFeeRate, minimumUserOutput int64) int64 {
	for routerOutput := int64(1); routerOutput <= 1_000; routerOutput++ {
		if orderInvariantOwnerNet(priorGross, priorProtocolFee, routerOutput, protocolFeeRate) >= minimumUserOutput {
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
