package dca

import (
	"math"

	u256 "gno.land/p/gnoswap/uint256/v1"
)

// Read-only constants: never pass them to a mutating u256 method.
var (
	q128         = u256.Zero().Lsh(u256.One(), 128)
	maxInt64U256 = u256.NewUintFromInt64(math.MaxInt64)
)

// Q128 returns a copy of 2^128, the accumulator scale.
func Q128() *u256.Uint {
	return q128.Clone()
}

// CalculateNextExecutionTimestamp returns the first slot strictly after
// currentTimestamp.
// Slots keep a fixed cadence from scheduledTimestamp,
// so a late execution skips missed slots instead of running them back to back.
// interval must be positive.
func CalculateNextExecutionTimestamp(scheduledTimestamp int64, currentTimestamp int64, interval int64) (int64, error) {
	if interval <= 0 {
		return 0, ErrInvalidInput
	}

	if currentTimestamp < scheduledTimestamp {
		return scheduledTimestamp + interval, nil
	}

	missedSlotCount := (currentTimestamp - scheduledTimestamp) / interval

	return scheduledTimestamp + (missedSlotCount+1)*interval, nil
}

// CalculateMinExecutionGap returns minExecutionGapRate (basis points) of
// interval in seconds, rounded up: the minimum time between two executions
// of a group.
func CalculateMinExecutionGap(interval int64, minExecutionGapRate int64) (int64, error) {
	if interval < 0 || minExecutionGapRate < 0 {
		return 0, ErrInvalidInput
	}

	return toInt64(u256.MulDivRoundingUp(
		u256.NewUint(uint64(interval)),
		u256.NewUint(uint64(minExecutionGapRate)),
		u256.NewUint(uint64(BasisPointDenominator)),
	))
}

// CalculateNextExecutionTimestampWithGap returns the first slot after
// currentTimestamp that is also at least minExecutionGap seconds after
// currentTimestamp.
// Like CalculateNextExecutionTimestamp, it keeps the cadence anchored at
// scheduledTimestamp, skipping slots that fall inside the gap.
func CalculateNextExecutionTimestampWithGap(scheduledTimestamp int64, currentTimestamp int64, interval int64, minExecutionGap int64) (int64, error) {
	after := currentTimestamp
	if minExecutionGap > 1 {
		after = currentTimestamp + minExecutionGap - 1
	}

	return CalculateNextExecutionTimestamp(scheduledTimestamp, after, interval)
}

// CalculateTickDeviation returns |tickA - tickB|.
func CalculateTickDeviation(tickA int32, tickB int32) int64 {
	tickDeviation := int64(tickA) - int64(tickB)
	if tickDeviation < 0 {
		return -tickDeviation
	}

	return tickDeviation
}

// CalculateCreationFeeAmount returns
// ceil(orderAmount * creationFeeRate / BasisPointDenominator),
// the fee prepaid at order creation in input-token units.
// Rounding up favors the protocol.
func CalculateCreationFeeAmount(orderAmount int64, creationFeeRate int64) (int64, error) {
	if orderAmount < 0 || creationFeeRate < 0 {
		return 0, ErrInvalidInput
	}

	return toInt64(u256.MulDivRoundingUp(
		u256.NewUint(uint64(orderAmount)),
		u256.NewUint(uint64(creationFeeRate)),
		u256.NewUint(uint64(BasisPointDenominator)),
	))
}

// CalculateExecutionFeeAmount returns
// floor(executedAmountIn * executionFeeRate / BasisPointDenominator),
// the executor's share of an execution's input, in input-token units.
func CalculateExecutionFeeAmount(executedAmountIn int64, executionFeeRate int64) (int64, error) {
	if executedAmountIn < 0 || executionFeeRate < 0 {
		return 0, ErrInvalidInput
	}

	return toInt64(u256.MulDiv(
		u256.NewUint(uint64(executedAmountIn)),
		u256.NewUint(uint64(executionFeeRate)),
		u256.NewUint(uint64(BasisPointDenominator)),
	))
}

// ScaleAmountOutMin rescales a keeper's output floor,
// quoted for expectedAmountIn, to the amountIn actually sold.
// The quoted minimum price is kept, rounding up.
// A zero floor or a zero expectedAmountIn returns amountOutMin unchanged.
func ScaleAmountOutMin(amountOutMin int64, amountIn int64, expectedAmountIn int64) (int64, error) {
	if amountIn < 0 {
		return 0, ErrInvalidInput
	}

	if amountOutMin <= 0 || expectedAmountIn <= 0 || expectedAmountIn == amountIn {
		return amountOutMin, nil
	}

	return toInt64(u256.MulDivRoundingUp(
		u256.NewUint(uint64(amountOutMin)),
		u256.NewUint(uint64(amountIn)),
		u256.NewUint(uint64(expectedAmountIn)),
	))
}

// CalculateProtocolFeeAmount returns
// amount * protocolFeeRate / BasisPointDenominator,
// rounded down, so the fee never exceeds the configured share.
// protocolFeeRate is in basis points, within [0, MaxProtocolFeeRate].
func CalculateProtocolFeeAmount(amount int64, protocolFeeRate int64) (int64, error) {
	if amount < 0 || protocolFeeRate < 0 || protocolFeeRate > MaxProtocolFeeRate {
		return 0, ErrInvalidInput
	}

	if amount == 0 || protocolFeeRate == 0 {
		return 0, nil
	}

	return toInt64(u256.MulDiv(
		u256.NewUint(uint64(amount)),
		u256.NewUint(uint64(protocolFeeRate)),
		u256.NewUint(uint64(BasisPointDenominator)),
	))
}

// CalculateOutputPerAmountX128 returns amountOut * 2^128 / amountIn,
// rounded down: the output per unit of input of one round,
// added to the group accumulator.
func CalculateOutputPerAmountX128(amountOut int64, amountIn int64) (*u256.Uint, error) {
	if amountIn <= 0 || amountOut < 0 {
		return nil, ErrInvalidInput
	}

	return u256.MulDiv(u256.NewUint(uint64(amountOut)), q128, u256.NewUint(uint64(amountIn))), nil
}

// CalculateOwedAmount returns
// amountPerExecution * (endAccumulatedX128 - debtX128) / 2^128, rounded down:
// the output accrued since the last payout.
func CalculateOwedAmount(amountPerExecution int64, endAccumulatedX128 *u256.Uint, debtX128 *u256.Uint) (*u256.Uint, error) {
	if endAccumulatedX128.Lt(debtX128) {
		return nil, ErrAccumulatorBackwards
	}

	delta := u256.Zero().Sub(endAccumulatedX128, debtX128)
	if delta.IsZero() || amountPerExecution <= 0 {
		return u256.Zero(), nil
	}

	return u256.MulDiv(delta, u256.NewUint(uint64(amountPerExecution)), q128), nil
}

// CalculatePayoutAndDebt returns the payout of one transfer (at most MaxInt64),
// the debt to store after paying it,
// and whether nothing remains owed up to endAccumulatedX128.
//
// A larger balance is paid over several payouts.
// The debt advances by ceil(payout * 2^128 / amountPerExecution),
// so rounding never pays out more than accrued.
func CalculatePayoutAndDebt(
	amountPerExecution int64,
	endAccumulatedX128 *u256.Uint,
	debtX128 *u256.Uint,
) (payoutAmount int64, newDebtX128 *u256.Uint, isFullyPaid bool, err error) {
	owedAmount, err := CalculateOwedAmount(amountPerExecution, endAccumulatedX128, debtX128)
	if err != nil {
		return 0, nil, false, err
	}

	// Everything owed fits in one transfer:
	// pay it all and move the debt to the end accumulator.
	if owedAmount.Lte(maxInt64U256) {
		return int64(owedAmount.Uint64()), endAccumulatedX128, true, nil
	}

	debtDelta := u256.MulDivRoundingUp(maxInt64U256, q128, u256.NewUint(uint64(amountPerExecution)))
	newDebtX128, overflow := u256.Zero().AddOverflow(debtX128, debtDelta)

	// Clamp to the end accumulator: covers both a wrapped sum
	// and a rounded-up delta that passes it.
	if overflow || newDebtX128.Gt(endAccumulatedX128) {
		newDebtX128 = endAccumulatedX128
	}

	return math.MaxInt64, newDebtX128, false, nil
}

// toInt64 converts a non-negative u256 to int64, or returns ErrOverflow.
func toInt64(v *u256.Uint) (int64, error) {
	if v.Gt(maxInt64U256) {
		return 0, ErrOverflow
	}

	return int64(v.Uint64()), nil
}
