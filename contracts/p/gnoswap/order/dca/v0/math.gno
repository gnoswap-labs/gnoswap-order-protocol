package dca

import (
	u256 "gno.land/p/gnoswap/uint256/v1"
)

// Read-only constants: never pass them to a mutating u256 method.
var (
	q128         = u256.Zero().Lsh(u256.One(), 128)
	maxInt64U256 = u256.NewUint(uint64(MaxInt64))
)

// Q128 returns a copy of 2^128, the accumulator scale.
func Q128() *u256.Uint {
	return q128.Clone()
}

// NextExecutionAfter returns the first slot strictly after now.
// Slots keep a fixed cadence from scheduledAt,
// so a late execution skips missed slots instead of running them back to back.
// interval must be positive.
func NextExecutionAfter(scheduledAt int64, now int64, interval int64) int64 {
	if now < scheduledAt {
		return scheduledAt + interval
	}

	missed := (now - scheduledAt) / interval

	return scheduledAt + (missed+1)*interval
}

// ExecutionGap returns gapBps of interval in seconds, rounded up:
// the minimum time between two rounds of a group.
func ExecutionGap(interval int64, gapBps int64) (int64, error) {
	if interval < 0 || gapBps < 0 {
		return 0, ErrInvalidInput
	}

	return toInt64(u256.MulDivRoundingUp(
		u256.NewUint(uint64(interval)),
		u256.NewUint(uint64(gapBps)),
		u256.NewUint(uint64(BpsDenominator)),
	))
}

// NextExecutionSlot returns the first slot after now
// that is also at least minGap seconds after now.
// Like NextExecutionAfter, it keeps the cadence anchored at scheduledAt,
// skipping slots that fall inside the gap.
func NextExecutionSlot(scheduledAt int64, now int64, interval int64, minGap int64) int64 {
	after := now
	if minGap > 1 {
		after = now + minGap - 1
	}

	return NextExecutionAfter(scheduledAt, after, interval)
}

// TickDeviation returns |a - b|.
func TickDeviation(a int32, b int32) int64 {
	d := int64(a) - int64(b)
	if d < 0 {
		return -d
	}

	return d
}

// CreationFee returns ceil(totalAmount * feeBps / BpsDenominator),
// the fee prepaid at order creation in input-token units.
// Rounding up favors the protocol.
func CreationFee(totalAmount int64, feeBps int64) (int64, error) {
	if totalAmount < 0 || feeBps < 0 {
		return 0, ErrInvalidInput
	}

	return toInt64(u256.MulDivRoundingUp(
		u256.NewUint(uint64(totalAmount)),
		u256.NewUint(uint64(feeBps)),
		u256.NewUint(uint64(BpsDenominator)),
	))
}

// ExecutionFee returns floor(amountIn * feeBps / BpsDenominator),
// the executor's share of a round's input.
func ExecutionFee(amountIn int64, feeBps int64) (int64, error) {
	if amountIn < 0 || feeBps < 0 {
		return 0, ErrInvalidInput
	}

	return toInt64(u256.MulDiv(
		u256.NewUint(uint64(amountIn)),
		u256.NewUint(uint64(feeBps)),
		u256.NewUint(uint64(BpsDenominator)),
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

// AccumulatorDelta returns amountOut * 2^128 / amountIn, rounded down:
// the output per unit of input of one round.
func AccumulatorDelta(amountOut int64, amountIn int64) (*u256.Uint, error) {
	if amountIn <= 0 || amountOut < 0 {
		return nil, ErrInvalidInput
	}

	return u256.MulDiv(u256.NewUint(uint64(amountOut)), q128, u256.NewUint(uint64(amountIn))), nil
}

// OwedOutput returns rate * (endAccX128 - debtX128) / 2^128, rounded down:
// the output accrued since the last settlement.
func OwedOutput(rate int64, endAccX128 *u256.Uint, debtX128 *u256.Uint) (*u256.Uint, error) {
	if endAccX128.Lt(debtX128) {
		return nil, ErrAccumulatorBackwards
	}

	delta := u256.Zero().Sub(endAccX128, debtX128)
	if delta.IsZero() || rate <= 0 {
		return u256.Zero(), nil
	}

	return u256.MulDiv(delta, u256.NewUint(uint64(rate)), q128), nil
}

// Settle returns the payout of one transfer (at most MaxInt64),
// the debt to store after paying it,
// and whether nothing remains owed up to endAccX128.
//
// A larger balance is paid over several settlements.
// The debt advances by ceil(payout * 2^128 / rate),
// so rounding never pays out more than accrued.
func Settle(rate int64, endAccX128 *u256.Uint, debtX128 *u256.Uint) (int64, *u256.Uint, bool, error) {
	owed, err := OwedOutput(rate, endAccX128, debtX128)
	if err != nil {
		return 0, nil, false, err
	}

	if owed.Lte(maxInt64U256) {
		return int64(owed.Uint64()), endAccX128, true, nil
	}

	debtDelta := u256.MulDivRoundingUp(maxInt64U256, q128, u256.NewUint(uint64(rate)))
	newDebt, overflow := u256.Zero().AddOverflow(debtX128, debtDelta)
	// Clamp to endAcc: covers both a wrapped sum
	// and a rounded-up delta that passes endAcc.
	if overflow || newDebt.Gt(endAccX128) {
		newDebt = endAccX128
	}

	return MaxInt64, newDebt, false, nil
}

// toInt64 converts a non-negative u256 to int64, or returns ErrOverflow.
func toInt64(v *u256.Uint) (int64, error) {
	if v.Gt(maxInt64U256) {
		return 0, ErrOverflow
	}

	return int64(v.Uint64()), nil
}
