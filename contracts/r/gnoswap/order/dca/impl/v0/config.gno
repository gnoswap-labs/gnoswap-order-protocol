package impl

import (
	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	bptree "gno.land/p/nt/bptree/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
)

// SetCreationFeeRate sets the creation fee prepaid by later orders,
// in basis points of an order's total input. Admin or governance only.
func (d *dcaOrderImpl) SetCreationFeeRate(_ int, rlm realm, creationFeeRate int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if creationFeeRate < 0 || creationFeeRate > maxCreationFeeRate {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("creationFeeRate(%d) must be in [0, %d]", creationFeeRate, maxCreationFeeRate),
		).Error())
	}

	config := d.store.GetConfig()
	previousCreationFeeRate := config.CreationFeeRate()
	config.SetCreationFeeRate(creationFeeRate)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "creationFeeRate", previousCreationFeeRate, creationFeeRate)
}

// SetExecutionFeeRate sets the fee paid to the executor of each execution,
// in basis points of the execution input. Admin or governance only.
// The fee is global: it applies from the next execution to every order,
// bounded by maxExecutionFeeRate.
func (d *dcaOrderImpl) SetExecutionFeeRate(_ int, rlm realm, executionFeeRate int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if executionFeeRate < 0 || executionFeeRate > maxExecutionFeeRate {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("executionFeeRate(%d) must be in [0, %d]", executionFeeRate, maxExecutionFeeRate),
		).Error())
	}

	config := d.store.GetConfig()
	previousExecutionFeeRate := config.ExecutionFeeRate()
	config.SetExecutionFeeRate(executionFeeRate)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "executionFeeRate", previousExecutionFeeRate, executionFeeRate)
}

// SetOrderLimits sets the minimum input per execution
// and the maximum executions per order.
// Existing orders are unaffected. Admin or governance only.
func (d *dcaOrderImpl) SetOrderLimits(_ int, rlm realm, minAmountPerExecution int64, maxExecutionCount int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if minAmountPerExecution <= 0 {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("minAmountPerExecution(%d) must be positive", minAmountPerExecution),
		).Error())
	}

	if maxExecutionCount <= 0 || maxExecutionCount > maxExecutionCountLimit {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("maxExecutionCount(%d) must be in [1, %d]", maxExecutionCount, maxExecutionCountLimit),
		).Error())
	}

	config := d.store.GetConfig()
	previousMinAmountPerExecution := config.MinAmountPerExecution()
	previousMaxExecutionCount := config.MaxExecutionCount()
	config.SetMinAmountPerExecution(minAmountPerExecution)
	config.SetMaxExecutionCount(maxExecutionCount)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "minAmountPerExecution", previousMinAmountPerExecution, minAmountPerExecution)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxExecutionCount", previousMaxExecutionCount, maxExecutionCount)
}

// AddAllowedInterval allows new orders to use interval.
// Admin or governance only.
func (d *dcaOrderImpl) AddAllowedInterval(_ int, rlm realm, interval int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if interval < minAllowedInterval || interval > maxAllowedInterval {
		panic(makeErrorWithDetails(
			errInvalidInterval,
			ufmt.Sprintf("interval(%d) must be in [%d, %d]", interval, minAllowedInterval, maxAllowedInterval),
		).Error())
	}

	if err := d.store.GetConfig().AddAllowedInterval(interval); err != nil {
		panic(makeErrorWithDetails(errInvalidInterval, ufmt.Sprintf("interval(%d): %s", interval, err.Error())).Error())
	}

	emitAllowedIntervalUpdated(prev.Address(), prev.PkgPath(), interval, true)
}

// RemoveAllowedInterval stops new orders from using interval.
// Existing orders and groups of that interval keep running.
// At least one interval must stay allowed. Admin or governance only.
func (d *dcaOrderImpl) RemoveAllowedInterval(_ int, rlm realm, interval int64) {
	prev := d.assertIsAdminCall(0, rlm)

	config := d.store.GetConfig()
	if len(config.AllowedIntervals()) == 1 && config.IsAllowedInterval(interval) {
		panic(makeErrorWithDetails(errInvalidConfig, "at least one interval must stay allowed").Error())
	}

	if err := config.RemoveAllowedInterval(interval); err != nil {
		panic(makeErrorWithDetails(errInvalidInterval, ufmt.Sprintf("interval(%d): %s", interval, err.Error())).Error())
	}

	emitAllowedIntervalUpdated(prev.Address(), prev.PkgPath(), interval, false)
}

// SetPriceGuard configures the TWAP price guard. Admin or governance only.
func (d *dcaOrderImpl) SetPriceGuard(_ int, rlm realm, twapWindowSeconds int64, maxTwapTickDeviation int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if twapWindowSeconds < 0 || twapWindowSeconds > maxTwapWindowSeconds {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("twapWindowSeconds(%d) must be in [0, %d]", twapWindowSeconds, maxTwapWindowSeconds),
		).Error())
	}

	if maxTwapTickDeviation <= 0 || maxTwapTickDeviation > maxTwapTickDeviationLimit {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("maxTwapTickDeviation(%d) must be in [1, %d]", maxTwapTickDeviation, maxTwapTickDeviationLimit),
		).Error())
	}

	config := d.store.GetConfig()
	previousTwapWindowSeconds := config.TwapWindowSeconds()
	previousMaxTwapTickDeviation := config.MaxTwapTickDeviation()
	config.SetTwapWindowSeconds(twapWindowSeconds)
	config.SetMaxTwapTickDeviation(maxTwapTickDeviation)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "twapWindowSeconds", previousTwapWindowSeconds, twapWindowSeconds)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxTwapTickDeviation", previousMaxTwapTickDeviation, maxTwapTickDeviation)
}

// SetMinExecutionGapRate sets the minimum gap between a group's executions,
// in basis points of its interval. Admin or governance only.
func (d *dcaOrderImpl) SetMinExecutionGapRate(_ int, rlm realm, minExecutionGapRate int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if minExecutionGapRate < 0 || minExecutionGapRate > pdca.BasisPointDenominator {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("minExecutionGapRate(%d) must be in [0, %d]", minExecutionGapRate, pdca.BasisPointDenominator),
		).Error())
	}

	config := d.store.GetConfig()
	previousMinExecutionGapRate := config.MinExecutionGapRate()
	config.SetMinExecutionGapRate(minExecutionGapRate)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "minExecutionGapRate", previousMinExecutionGapRate, minExecutionGapRate)
}

// SetMaxClaimBatchSize caps the orders one ClaimGroupOrders call examines.
// Admin or governance only.
func (d *dcaOrderImpl) SetMaxClaimBatchSize(_ int, rlm realm, maxClaimBatchSize int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if maxClaimBatchSize <= 0 || maxClaimBatchSize > maxClaimBatchSizeLimit {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("maxClaimBatchSize(%d) must be in [1, %d]", maxClaimBatchSize, maxClaimBatchSizeLimit),
		).Error())
	}

	config := d.store.GetConfig()
	previousMaxClaimBatchSize := config.MaxClaimBatchSize()
	config.SetMaxClaimBatchSize(maxClaimBatchSize)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxClaimBatchSize", previousMaxClaimBatchSize, maxClaimBatchSize)
}

// WithdrawCreationFee transfers prepaid creation fees to recipient.
// Creation fees are tracked in pendingCreationFees, apart from order escrow
// and from pendingProtocolFees, so a withdrawal never touches order funds
// or protocol fees awaiting forwarding.
// Admin or governance only. Reverts while the withdraw operation is halted.
func (d *dcaOrderImpl) WithdrawCreationFee(_ int, rlm realm, tokenPath string, recipient address, amount int64) {
	assertIsNotHalted(halt.OperationWithdraw)
	prev := d.assertIsAdminCall(0, rlm)

	if !recipient.IsValid() || recipient == rlm.Address() {
		// Fees sent to this realm would be tracked by no ledger.
		panic(makeErrorWithDetails(errInvalidAddress, ufmt.Sprintf("recipient(%s)", recipient.String())).Error())
	}

	if amount <= 0 {
		panic(makeErrorWithDetails(errInvalidAmount, ufmt.Sprintf("amount(%d) must be positive", amount)).Error())
	}

	pendingCreationFees := d.store.GetPendingCreationFees()
	pendingAmount := getPendingCreationFeeAmount(pendingCreationFees, tokenPath)
	if amount > pendingAmount {
		panic(makeErrorWithDetails(
			errInsufficientCreationFee,
			ufmt.Sprintf("amount(%d) > pendingAmount(%d)", amount, pendingAmount),
		).Error())
	}

	remainingAmount := gnsmath.SafeSubInt64(pendingAmount, amount)
	if remainingAmount == 0 {
		pendingCreationFees.Remove(tokenPath)
	} else {
		pendingCreationFees.Set(tokenPath, remainingAmount)
	}

	common.SafeGRC20Transfer(0, rlm, tokenPath, recipient, amount)

	emitCreationFeeWithdrawn(prev.Address(), prev.PkgPath(), tokenPath, recipient, amount, remainingAmount)
}

// getPendingCreationFeeAmount returns the unwithdrawn creation fee of
// tokenPath, 0 if none.
func getPendingCreationFeeAmount(pendingCreationFees *bptree.BPTree, tokenPath string) int64 {
	value := pendingCreationFees.Get(tokenPath)
	if value == nil {
		return 0
	}

	return value.(int64)
}
