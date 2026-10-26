package impl

import (
	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
)

// SetCreationFeeBps sets the creation fee, in bps of an order's total input.
// Admin or governance only.
func (d *dcaOrderImpl) SetCreationFeeBps(_ int, rlm realm, feeBps int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	d.assertIsNotExecuting()
	prev := rlm.Previous()
	access.AssertIsAdminOrGovernance(prev.Address())

	if feeBps < 0 || feeBps > maxCreationFeeBps {
		panic(makeErrorWithDetails(errInvalidConfig, ufmt.Sprintf("feeBps(%d) must be in [0, %d]", feeBps, maxCreationFeeBps)).Error())
	}

	config := d.store.GetConfig()
	prevValue := config.CreationFeeBps()
	config.SetCreationFeeBps(feeBps)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "creationFeeBps", prevValue, feeBps)
}

// SetExecutionFeeBps sets the fee paid to the executor of each round,
// in bps of the round input. Admin or governance only.
// The fee is global: it applies from the next round to every order,
// bounded by maxExecutionFeeBps.
func (d *dcaOrderImpl) SetExecutionFeeBps(_ int, rlm realm, feeBps int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if feeBps < 0 || feeBps > maxExecutionFeeBps {
		panic(makeErrorWithDetails(errInvalidConfig, ufmt.Sprintf("feeBps(%d) must be in [0, %d]", feeBps, maxExecutionFeeBps)).Error())
	}

	config := d.store.GetConfig()
	prevValue := config.ExecutionFeeBps()
	config.SetExecutionFeeBps(feeBps)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "executionFeeBps", prevValue, feeBps)
}

// SetOrderLimits sets the minimum input per round
// and the maximum rounds per order.
// Existing orders are unaffected. Admin or governance only.
func (d *dcaOrderImpl) SetOrderLimits(_ int, rlm realm, minAmountPerExecution int64, maxTotalExecutions int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	d.assertIsNotExecuting()
	prev := rlm.Previous()
	access.AssertIsAdminOrGovernance(prev.Address())

	if minAmountPerExecution <= 0 {
		panic(makeErrorWithDetails(errInvalidConfig, ufmt.Sprintf("minAmountPerExecution(%d) must be positive", minAmountPerExecution)).Error())
	}

	if maxTotalExecutions <= 0 || maxTotalExecutions > hardMaxTotalExecutions {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("maxTotalExecutions(%d) must be in [1, %d]", maxTotalExecutions, hardMaxTotalExecutions),
		).Error())
	}

	config := d.store.GetConfig()
	prevMin := config.MinAmountPerExecution()
	prevMax := config.MaxTotalExecutions()
	config.SetMinAmountPerExecution(minAmountPerExecution)
	config.SetMaxTotalExecutions(maxTotalExecutions)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "minAmountPerExecution", prevMin, minAmountPerExecution)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxTotalExecutions", prevMax, maxTotalExecutions)
}

// AddAllowedInterval allows new orders to use interval.
// Admin or governance only.
func (d *dcaOrderImpl) AddAllowedInterval(_ int, rlm realm, interval int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if interval < minIntervalBound || interval > maxIntervalBound {
		panic(makeErrorWithDetails(
			errInvalidInterval,
			ufmt.Sprintf("interval(%d) must be in [%d, %d]", interval, minIntervalBound, maxIntervalBound),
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
func (d *dcaOrderImpl) SetPriceGuard(_ int, rlm realm, twapWindow int64, maxTickDeviation int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if twapWindow < 0 || twapWindow > maxTwapWindow {
		panic(makeErrorWithDetails(errInvalidConfig, ufmt.Sprintf("twapWindow(%d) must be in [0, %d]", twapWindow, maxTwapWindow)).Error())
	}

	if maxTickDeviation <= 0 || maxTickDeviation > maxTickDeviationCap {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("maxTickDeviation(%d) must be in [1, %d]", maxTickDeviation, maxTickDeviationCap),
		).Error())
	}

	config := d.store.GetConfig()
	prevWindow := config.TwapWindow()
	prevDeviation := config.MaxTickDeviation()
	config.SetTwapWindow(twapWindow)
	config.SetMaxTickDeviation(maxTickDeviation)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "twapWindow", prevWindow, twapWindow)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxTickDeviation", prevDeviation, maxTickDeviation)
}

// SetExecutionGap sets the minimum gap between a group's rounds,
// in bps of its interval. Admin or governance only.
func (d *dcaOrderImpl) SetExecutionGap(_ int, rlm realm, minExecutionGapBps int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if minExecutionGapBps < 0 || minExecutionGapBps > pdca.BpsDenominator {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("minExecutionGapBps(%d) must be in [0, %d]", minExecutionGapBps, pdca.BpsDenominator),
		).Error())
	}

	config := d.store.GetConfig()
	prevGap := config.MinExecutionGapBps()
	config.SetMinExecutionGapBps(minExecutionGapBps)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "minExecutionGapBps", prevGap, minExecutionGapBps)
}

// SetMaxSettleBatch caps the orders one SettleGroup call examines.
// Admin or governance only.
func (d *dcaOrderImpl) SetMaxSettleBatch(_ int, rlm realm, maxSettleBatch int64) {
	prev := d.assertIsAdminCall(0, rlm)

	if maxSettleBatch <= 0 || maxSettleBatch > hardMaxSettleBatch {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("maxSettleBatch(%d) must be in [1, %d]", maxSettleBatch, hardMaxSettleBatch),
		).Error())
	}

	config := d.store.GetConfig()
	prevValue := config.MaxSettleBatch()
	config.SetMaxSettleBatch(maxSettleBatch)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxSettleBatch", prevValue, maxSettleBatch)
}

// WithdrawFee transfers prepaid creation fees to recipient.
// Fees are tracked apart from order escrow,
// so a withdrawal never touches order funds.
// Admin or governance only.
//
// protocol_fee.AddToProtocolFee accepts only pool, position, router,
// and staker callers, so fees are withdrawn here until this realm is allowed.
func (d *dcaOrderImpl) WithdrawFee(_ int, rlm realm, tokenPath string, recipient address, amount int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	assertIsNotHalted(halt.OperationWithdraw)
	d.assertIsNotExecuting()
	prev := rlm.Previous()
	access.AssertIsAdminOrGovernance(prev.Address())

	if !recipient.IsValid() || recipient == rlm.Address() {
		// Fees sent to this realm would be tracked by no ledger.
		panic(makeErrorWithDetails(errInvalidAddress, ufmt.Sprintf("recipient(%s)", recipient.String())).Error())
	}

	if amount <= 0 {
		panic(makeErrorWithDetails(errInvalidAmount, ufmt.Sprintf("amount(%d) must be positive", amount)).Error())
	}

	pending := d.pendingFee(tokenPath)
	if amount > pending {
		panic(makeErrorWithDetails(errInsufficientFee, ufmt.Sprintf("amount(%d) > pending(%d)", amount, pending)).Error())
	}

	remaining := gnsmath.SafeSubInt64(pending, amount)
	fees := d.store.GetPendingFees()
	if remaining == 0 {
		fees.Remove(tokenPath)
	} else {
		fees.Set(tokenPath, remaining)
	}

	common.SafeGRC20Transfer(0, rlm, tokenPath, recipient, amount)

	emitFeeWithdrawn(prev.Address(), prev.PkgPath(), tokenPath, recipient, amount, remaining)
}
