package dca

import (
	"math"

	"gno.land/p/gnoswap/gnsmath/v1"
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
// interval must be positive and the timestamps non-negative;
// a next slot above math.MaxInt64 returns ErrOverflow.
func CalculateNextExecutionTimestamp(scheduledTimestamp int64, currentTimestamp int64, interval int64) (int64, error) {
	if interval <= 0 || scheduledTimestamp < 0 || currentTimestamp < 0 {
		return 0, ErrInvalidInput
	}

	// Slots from scheduledTimestamp to the next one, at least one,
	// and the most that stay within math.MaxInt64.
	maxSlotCount := (math.MaxInt64 - scheduledTimestamp) / interval

	slotCount := int64(1)

	if currentTimestamp >= scheduledTimestamp {
		elapsedSlotCount := (currentTimestamp - scheduledTimestamp) / interval
		if elapsedSlotCount >= maxSlotCount {
			return 0, ErrOverflow
		}

		slotCount = gnsmath.SafeAddInt64(elapsedSlotCount, 1)
	}

	if slotCount > maxSlotCount {
		return 0, ErrOverflow
	}

	return gnsmath.SafeAddInt64(scheduledTimestamp, gnsmath.SafeMulInt64(slotCount, interval)), nil
}

// CalculateFirstSlotTimestamp returns the first slot at or after
// currentTimestamp, that is the smallest t >= currentTimestamp
// with t % interval == slotOffset.
// interval must be positive and slotOffset in [0, interval).
func CalculateFirstSlotTimestamp(currentTimestamp int64, interval int64, slotOffset int64) (int64, error) {
	if interval <= 0 || slotOffset < 0 || slotOffset >= interval || currentTimestamp < 0 {
		return 0, ErrInvalidInput
	}

	// slotOffset and the remainder are both in [0, interval),
	// so the wait stays within [0, interval) without overflowing.
	wait := slotOffset - currentTimestamp%interval
	if wait < 0 {
		wait = gnsmath.SafeAddInt64(wait, interval)
	}

	if currentTimestamp > math.MaxInt64-wait {
		return 0, ErrOverflow
	}

	return gnsmath.SafeAddInt64(currentTimestamp, wait), nil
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

	return NextExecutionAfter(scheduledAt, after, interval)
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
// Config.SetExecutionFeeRate bounds the rate to [0, MaxExecutionFeeRate].
func CalculateExecutionFeeAmount(amount int64, executionFeeRate int64) (int64, error) {
	if amount < 0 || executionFeeRate < 0 {
		return 0, ErrInvalidInput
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

// CalculatePayout returns the output accrued since the last payout,
// amountPerExecution * (endAccumulatedX128 - debtX128) / 2^128 rounded down,
// paid in one transfer: a GRC20 total supply is at most math.MaxInt64, so
// the escrow, and any order's share of it, never exceeds one int64 transfer.
// After paying it the order's debt is endAccumulatedX128.
func CalculatePayout(amountPerExecution int64, endAccumulatedX128 *u256.Uint, debtX128 *u256.Uint) (int64, error) {
	owedAmount, err := CalculateOwedAmount(amountPerExecution, endAccumulatedX128, debtX128)
	if err != nil {
		return 0, err
	}

	return toInt64(owedAmount)
}

// toInt64 converts a non-negative u256 to int64, or returns ErrOverflow.
func toInt64(v *u256.Uint) (int64, error) {
	if v.Gt(maxInt64U256) {
		return 0, ErrOverflow
	}

	return int64(v.Uint64()), nil
}
