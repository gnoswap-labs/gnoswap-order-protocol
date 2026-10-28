package impl

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"
)

// assertIsNotExecuting rejects re-entry from the swap
// into any state-changing entry point.
func (d *dcaOrderImpl) assertIsNotExecuting() {
	if d.store.IsExecuting() {
		panic(makeErrorWithDetails(errReentrant, "group execution in progress").Error())
	}
}

// assertIsValidPair checks that inputToken and outputToken differ
// and that at least one direct pool connects them.
func assertIsValidPair(inputToken string, outputToken string) {
	if inputToken == outputToken {
		panic(makeErrorWithDetails(errInvalidToken, ufmt.Sprintf("inputToken and outputToken are both %s", inputToken)).Error())
	}

	if len(getCandidatePools(inputToken, outputToken)) == 0 {
		panic(makeErrorWithDetails(errInvalidPool, ufmt.Sprintf("no pool for %s -> %s", inputToken, outputToken)).Error())
	}
}

// assertIsAllowedInterval checks that new orders may use interval.
func assertIsAllowedInterval(config *pdca.Config, interval int64) {
	if !config.IsAllowedInterval(interval) {
		panic(makeErrorWithDetails(errInvalidInterval, ufmt.Sprintf("interval(%d)", interval)).Error())
	}
}

// assertIsAllowedSlot checks that new orders may use slotOffset at interval.
func assertIsAllowedSlot(config *pdca.Config, interval int64, slotOffset int64) {
	if !config.IsAllowedSlot(interval, slotOffset) {
		panic(makeErrorWithDetails(
			errInvalidSlotOffset,
			ufmt.Sprintf("slotOffset(%d) must be a multiple of %d in [0, %d)", slotOffset, config.SlotStep(interval), interval),
		).Error())
	}
}

// assertIsValidOrderSize checks the order against the configured limits.
func assertIsValidOrderSize(config *pdca.Config, amountPerExecution int64, executionCount int64) {
	if amountPerExecution < config.MinAmountPerExecution() {
		panic(makeErrorWithDetails(
			errInvalidAmount,
			ufmt.Sprintf("amountPerExecution(%d) must be >= %d", amountPerExecution, config.MinAmountPerExecution()),
		).Error())
	}

	if executionCount <= 0 || executionCount > config.MaxExecutionCount() {
		panic(makeErrorWithDetails(
			errInvalidExecutionCount,
			ufmt.Sprintf("executionCount(%d) must be in [1, %d]", executionCount, config.MaxExecutionCount()),
		).Error())
	}
}

// assertIsOrderOwner checks that caller owns the order.
func assertIsOrderOwner(order *pdca.Order, caller address) {
	if order.Owner() != caller {
		panic(makeErrorWithDetails(errNotOrderOwner, ufmt.Sprintf("orderId(%d)", order.ID())).Error())
	}
}

// assertIsValidExecutionFeeRate checks that the rate is within
// [0, pdca.MaxExecutionFeeRate] basis points.
func assertIsValidExecutionFeeRate(executionFeeRate int64) {
	if executionFeeRate < 0 || executionFeeRate > pdca.MaxExecutionFeeRate {
		panic(makeErrorWithDetails(
			errInvalidExecutionFeeRate,
			ufmt.Sprintf("executionFeeRate(%d) must be in [0, %d]", executionFeeRate, pdca.MaxExecutionFeeRate),
		).Error())
	}
}
