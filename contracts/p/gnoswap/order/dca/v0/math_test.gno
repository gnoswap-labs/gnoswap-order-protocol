package dca

import (
	"math"
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

// accPerUnit returns the accumulator of rounds that paid out per in,
// that is out * 2^128 / in, rounded down.
func accPerUnit(out uint64, in uint64) *u256.Uint {
	return u256.MulDiv(u256.NewUint(out), Q128(), u256.NewUint(in))
}

func TestQ128(t *testing.T) {
	tests := []struct {
		name     string
		mutate   bool
		expected string
	}{
		{name: "returns 2^128", mutate: false, expected: "340282366920938463463374607431768211456"},
		{name: "returns a fresh value", mutate: true, expected: "340282366920938463463374607431768211456"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if tt.mutate {
				q := Q128()
				q.Add(q, u256.One())
			}

			uassert.Equal(t, tt.expected, Q128().ToString())
		})
	}
}

func TestCalculateNextExecutionTimestamp(t *testing.T) {
	tests := []struct {
		name               string
		scheduledTimestamp int64
		currentTimestamp   int64
		interval           int64
		expected           int64
		expectedError      error
	}{
		{name: "on time", scheduledTimestamp: 1000, currentTimestamp: 1000, interval: 60, expected: 1060},
		{name: "slightly late keeps cadence", scheduledTimestamp: 1000, currentTimestamp: 1030, interval: 60, expected: 1060},
		{name: "exactly one slot late", scheduledTimestamp: 1000, currentTimestamp: 1060, interval: 60, expected: 1120},
		{name: "several slots late skips missed slots", scheduledTimestamp: 1000, currentTimestamp: 1210, interval: 60, expected: 1240},
		{name: "early call is defensive", scheduledTimestamp: 1000, currentTimestamp: 990, interval: 60, expected: 1060},
		{name: "daily interval", scheduledTimestamp: 0, currentTimestamp: testDay*3 + 1, interval: testDay, expected: testDay * 4},
		{name: "first slot at time zero", scheduledTimestamp: 0, currentTimestamp: 0, interval: testMinute, expected: testMinute},
		{name: "one second before the next slot", scheduledTimestamp: 1000, currentTimestamp: 1059, interval: 60, expected: 1060},
		{name: "zero interval", scheduledTimestamp: 1000, currentTimestamp: 1000, interval: 0, expectedError: ErrInvalidInput},
		{name: "negative interval", scheduledTimestamp: 1000, currentTimestamp: 1000, interval: -60, expectedError: ErrInvalidInput},
		{name: "negative scheduled timestamp", scheduledTimestamp: -1, currentTimestamp: 1000, interval: 60, expectedError: ErrInvalidInput},
		{name: "negative current timestamp", scheduledTimestamp: 1000, currentTimestamp: -1, interval: 60, expectedError: ErrInvalidInput},
		{name: "next slot of exactly the largest int64", scheduledTimestamp: math.MaxInt64 - 60, currentTimestamp: math.MaxInt64 - 60, interval: 60, expected: math.MaxInt64},
		{name: "early call past the largest int64", scheduledTimestamp: math.MaxInt64 - 59, currentTimestamp: 0, interval: 60, expectedError: ErrOverflow},
		{name: "late call on the largest int64 slot", scheduledTimestamp: math.MaxInt64 - 120, currentTimestamp: math.MaxInt64 - 1, interval: 60, expected: math.MaxInt64},
		{name: "late call past the largest int64", scheduledTimestamp: math.MaxInt64 - 120, currentTimestamp: math.MaxInt64, interval: 60, expectedError: ErrOverflow},
		{name: "on time with a minute interval", scheduledTimestamp: 1000, currentTimestamp: 1000, interval: 60, expected: 1060},
		{name: "largest timestamp with a one-second interval", scheduledTimestamp: 0, currentTimestamp: math.MaxInt64, interval: 1, expectedError: ErrOverflow},
		{name: "last representable slot with a one-second interval", scheduledTimestamp: 0, currentTimestamp: math.MaxInt64 - 1, interval: 1, expected: math.MaxInt64},
		{name: "largest interval from time zero", scheduledTimestamp: 0, currentTimestamp: 0, interval: math.MaxInt64, expected: math.MaxInt64},
		{name: "largest interval overflows from a later slot", scheduledTimestamp: 1, currentTimestamp: 1, interval: math.MaxInt64, expectedError: ErrOverflow},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			nextExecutionTimestamp, err := CalculateNextExecutionTimestamp(tt.scheduledTimestamp, tt.currentTimestamp, tt.interval)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, nextExecutionTimestamp)
		})
	}
}

func TestCalculateFirstSlotTimestamp(t *testing.T) {
	tests := []struct {
		name             string
		currentTimestamp int64
		interval         int64
		slotOffset       int64
		expected         int64
		expectedError    error
	}{
		{name: "on the slot runs now", currentTimestamp: testDay*3 + 9*testHour, interval: testDay, slotOffset: 9 * testHour, expected: testDay*3 + 9*testHour},
		{name: "before the slot waits for it", currentTimestamp: testDay * 3, interval: testDay, slotOffset: 9 * testHour, expected: testDay*3 + 9*testHour},
		{name: "after the slot waits for the next one", currentTimestamp: testDay*3 + 9*testHour + 1, interval: testDay, slotOffset: 9 * testHour, expected: testDay*4 + 9*testHour},
		{name: "offset 0 aligns to the boundary", currentTimestamp: 1_000, interval: testMinute, slotOffset: 0, expected: 1_020},
		{name: "last offset", currentTimestamp: 0, interval: testMinute, slotOffset: testMinute - 1, expected: testMinute - 1},
		{name: "zero interval", currentTimestamp: 1_000, interval: 0, slotOffset: 0, expectedError: ErrInvalidInput},
		{name: "negative offset", currentTimestamp: 1_000, interval: testMinute, slotOffset: -1, expectedError: ErrInvalidInput},
		{name: "offset of a full interval", currentTimestamp: 1_000, interval: testMinute, slotOffset: testMinute, expectedError: ErrInvalidInput},
		{name: "negative timestamp", currentTimestamp: -1, interval: testMinute, slotOffset: 0, expectedError: ErrInvalidInput},
		{name: "time zero on offset 0", currentTimestamp: 0, interval: testDay, slotOffset: 0, expected: 0},
		{name: "one second after the slot waits a full interval", currentTimestamp: 1, interval: testMinute, slotOffset: 0, expected: testMinute},
		{name: "weekly slot", currentTimestamp: 0, interval: 7 * testDay, slotOffset: 4 * testDay, expected: 4 * testDay},
		{name: "negative interval", currentTimestamp: 1_000, interval: -testMinute, slotOffset: 0, expectedError: ErrInvalidInput},
		{name: "offset above the interval", currentTimestamp: 1_000, interval: testMinute, slotOffset: testMinute + 1, expectedError: ErrInvalidInput},
		// math.MaxInt64 % 60 == 7.
		{name: "largest timestamp on its slot", currentTimestamp: math.MaxInt64, interval: testMinute, slotOffset: 7, expected: math.MaxInt64},
		{name: "largest timestamp one second before the slot", currentTimestamp: math.MaxInt64 - 1, interval: testMinute, slotOffset: 7, expected: math.MaxInt64},
		{name: "overflow past the largest timestamp", currentTimestamp: math.MaxInt64, interval: testMinute, slotOffset: 8, expectedError: ErrOverflow},
		{name: "overflow", currentTimestamp: math.MaxInt64 - 1, interval: testDay, slotOffset: 0, expectedError: ErrOverflow},
		// The wait stays below the interval even when it is near math.MaxInt64.
		{name: "largest interval with its last offset", currentTimestamp: 5, interval: math.MaxInt64, slotOffset: math.MaxInt64 - 1, expected: math.MaxInt64 - 1},
		{name: "largest interval past its offset", currentTimestamp: 5, interval: math.MaxInt64, slotOffset: 4, expectedError: ErrOverflow},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			timestamp, err := CalculateFirstSlotTimestamp(tt.currentTimestamp, tt.interval, tt.slotOffset)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, timestamp)
		})
	}
}

func TestCalculateExecutionFeeAmount(t *testing.T) {
	tests := []struct {
		name             string
		amount           int64
		executionFeeRate int64
		expected         int64
		expectedError    error
	}{
		{name: "zero rate", amount: 1_000, executionFeeRate: 0, expected: 0},
		{name: "zero amount", amount: 0, executionFeeRate: 30, expected: 0},
		{name: "rounds down", amount: 999, executionFeeRate: 30, expected: 2},
		{name: "exact", amount: 10_000, executionFeeRate: 30, expected: 30},
		{name: "maximum rate is 10%", amount: 1_000, executionFeeRate: MaxExecutionFeeRate, expected: 100},
		{name: "router's default rate", amount: 10_000, executionFeeRate: 15, expected: 15},
		{name: "large amount stays exact", amount: math.MaxInt64, executionFeeRate: 500, expected: math.MaxInt64 / 20},
		{name: "negative amount", amount: -1, executionFeeRate: 30, expectedError: ErrInvalidInput},
		{name: "largest amount at the maximum rate", amount: math.MaxInt64, executionFeeRate: MaxExecutionFeeRate, expected: math.MaxInt64 / 10},
		{name: "fee below one unit rounds to zero", amount: 3, executionFeeRate: 1, expected: 0},
		{name: "zero amount and rate", amount: 0, executionFeeRate: 0, expected: 0},
		{name: "rate above maximum is bounded by the config, not here", amount: 1_000, executionFeeRate: MaxExecutionFeeRate + 10, expected: 101},
		{name: "fee past the largest int64 overflows", amount: math.MaxInt64, executionFeeRate: 2 * BasisPointDenominator, expectedError: ErrOverflow},
		{name: "negative amount and rate", amount: -1, executionFeeRate: -1, expectedError: ErrInvalidInput},
		{name: "negative rate", amount: 1_000, executionFeeRate: -1, expectedError: ErrInvalidInput},
		{name: "negative rate with a zero amount", amount: 0, executionFeeRate: -1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionFeeAmount, err := CalculateExecutionFeeAmount(tt.amount, tt.executionFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, executionFeeAmount)
		})
	}
}

func TestCalculatePayoutExecutionFeeAmount(t *testing.T) {
	maxU256 := u256.Zero().Sub(u256.Zero(), u256.One())

	tests := []struct {
		name             string
		paidGrossAmount  *u256.Uint
		grossAmount      int64
		executionFeeRate int64
		expected         int64
		expectedError    error
	}{
		{name: "first payout", paidGrossAmount: u256.Zero(), grossAmount: 10_000, executionFeeRate: 15, expected: 15},
		{name: "first payout rounds down", paidGrossAmount: u256.Zero(), grossAmount: 999, executionFeeRate: 15, expected: 1},
		{name: "small payout below one unit of fee", paidGrossAmount: u256.Zero(), grossAmount: 600, executionFeeRate: 15, expected: 0},
		// fee(1200) - fee(600) = 1 - 0: the remainder of earlier payouts is charged.
		{name: "later payout charges the carried remainder", paidGrossAmount: u256.NewUint(600), grossAmount: 600, executionFeeRate: 15, expected: 1},
		// fee(2) - fee(1) = 1 - 0 at 10%: up to ceil of this payout's share.
		{name: "one unit at the maximum rate after the boundary", paidGrossAmount: u256.NewUint(9), grossAmount: 1, executionFeeRate: MaxExecutionFeeRate, expected: 1},
		{name: "zero gross amount", paidGrossAmount: u256.NewUint(600), grossAmount: 0, executionFeeRate: 15, expected: 0},
		{name: "zero rate", paidGrossAmount: u256.NewUint(600), grossAmount: 10_000, executionFeeRate: 0, expected: 0},
		{name: "maximum rate", paidGrossAmount: u256.Zero(), grossAmount: 1_000, executionFeeRate: MaxExecutionFeeRate, expected: 100},
		{name: "largest payout at the maximum rate", paidGrossAmount: u256.Zero(), grossAmount: math.MaxInt64, executionFeeRate: MaxExecutionFeeRate, expected: math.MaxInt64 / 10},
		{name: "paid amount above int64", paidGrossAmount: u256.NewUint(math.MaxUint64), grossAmount: 10_000, executionFeeRate: 15, expected: 15},
		{name: "negative gross amount", paidGrossAmount: u256.Zero(), grossAmount: -1, executionFeeRate: 15, expectedError: ErrInvalidInput},
		{name: "negative rate", paidGrossAmount: u256.Zero(), grossAmount: 1_000, executionFeeRate: -1, expectedError: ErrInvalidInput},
		{name: "rate above the maximum", paidGrossAmount: u256.Zero(), grossAmount: 1_000, executionFeeRate: MaxExecutionFeeRate + 1, expectedError: ErrInvalidInput},
		{name: "paid amount overflows", paidGrossAmount: maxU256, grossAmount: 1, executionFeeRate: 15, expectedError: ErrOverflow},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionFeeAmount, err := CalculatePayoutExecutionFeeAmount(tt.paidGrossAmount, tt.grossAmount, tt.executionFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, executionFeeAmount)
		})
	}
}

// TestCalculatePayoutExecutionFeeAmountIsCumulative splits one gross output
// into payouts of various sizes: the fees always sum to the fee of the total,
// and each payout keeps at least CalculateMinNetAmountOut of its gross amount.
func TestCalculatePayoutExecutionFeeAmountIsCumulative(t *testing.T) {
	tests := []struct {
		name             string
		grossAmounts     []int64
		executionFeeRate int64
	}{
		{name: "many payouts below one unit of fee", grossAmounts: []int64{600, 600, 600, 600, 600, 600, 600, 600, 600, 600}, executionFeeRate: 15},
		{name: "single units at the maximum rate", grossAmounts: []int64{1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, executionFeeRate: MaxExecutionFeeRate},
		{name: "mixed sizes", grossAmounts: []int64{7, 12_345, 1, 999, 0, 66_667, 3}, executionFeeRate: 333},
		{name: "one-basis-point rate", grossAmounts: []int64{9_999, 1, 9_999, 1}, executionFeeRate: 1},
		{name: "large payouts", grossAmounts: []int64{math.MaxInt64 / 4, math.MaxInt64 / 4, math.MaxInt64 / 4}, executionFeeRate: 999},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			paidGrossAmount := u256.Zero()
			totalFeeAmount := int64(0)

			for _, grossAmount := range tt.grossAmounts {
				executionFeeAmount, err := CalculatePayoutExecutionFeeAmount(paidGrossAmount, grossAmount, tt.executionFeeRate)
				urequire.NoError(t, err)

				minNetAmountOut, err := CalculateMinNetAmountOut(grossAmount, tt.executionFeeRate)
				urequire.NoError(t, err)
				uassert.True(t, grossAmount-executionFeeAmount >= minNetAmountOut)
				uassert.True(t, executionFeeAmount >= 0 && executionFeeAmount <= grossAmount)

				totalFeeAmount += executionFeeAmount
				paidGrossAmount = u256.Zero().Add(paidGrossAmount, u256.NewUint(uint64(grossAmount)))
			}

			expectedFeeAmount, err := toInt64(calculateExecutionFeeAmountU256(paidGrossAmount, tt.executionFeeRate))
			urequire.NoError(t, err)
			uassert.Equal(t, expectedFeeAmount, totalFeeAmount)
		})
	}
}

func TestCalculateMinNetAmountOut(t *testing.T) {
	tests := []struct {
		name             string
		grossAmount      int64
		executionFeeRate int64
		expected         int64
		expectedError    error
	}{
		{name: "zero rate keeps the gross amount", grossAmount: 1_000, executionFeeRate: 0, expected: 1_000},
		{name: "default rate rounds down", grossAmount: 1_000, executionFeeRate: 15, expected: 998},
		{name: "maximum rate", grossAmount: 1_000, executionFeeRate: MaxExecutionFeeRate, expected: 900},
		{name: "one unit at the maximum rate", grossAmount: 1, executionFeeRate: MaxExecutionFeeRate, expected: 0},
		{name: "two units at the maximum rate", grossAmount: 2, executionFeeRate: MaxExecutionFeeRate, expected: 1},
		{name: "zero gross amount", grossAmount: 0, executionFeeRate: 15, expected: 0},
		{name: "largest gross amount", grossAmount: math.MaxInt64, executionFeeRate: MaxExecutionFeeRate, expected: 8_301_034_833_169_298_226},
		{name: "negative gross amount", grossAmount: -1, executionFeeRate: 15, expectedError: ErrInvalidInput},
		{name: "negative rate", grossAmount: 1_000, executionFeeRate: -1, expectedError: ErrInvalidInput},
		{name: "rate above the maximum", grossAmount: 1_000, executionFeeRate: MaxExecutionFeeRate + 1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			minNetAmountOut, err := CalculateMinNetAmountOut(tt.grossAmount, tt.executionFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, minNetAmountOut)
		})
	}
}

func TestCalculateMinExecutionGap(t *testing.T) {
	tests := []struct {
		name                string
		interval            int64
		minExecutionGapRate int64
		expected            int64
		expectedError       error
	}{
		{name: "half an interval", interval: testMinute, minExecutionGapRate: 5_000, expected: 30},
		{name: "no gap", interval: testMinute, minExecutionGapRate: 0, expected: 0},
		{name: "full interval", interval: testDay, minExecutionGapRate: BasisPointDenominator, expected: testDay},
		{name: "rounds up", interval: testMinute, minExecutionGapRate: 1, expected: 1},
		{name: "negative interval", interval: -1, minExecutionGapRate: 1, expectedError: ErrInvalidInput},
		{name: "negative gap", interval: testMinute, minExecutionGapRate: -1, expectedError: ErrInvalidInput},
		{name: "zero interval", interval: 0, minExecutionGapRate: 5_000, expected: 0},
		{name: "exact half rounds nothing", interval: testDay, minExecutionGapRate: 5_000, expected: testDay / 2},
		{name: "just below a full interval rounds up", interval: testMinute, minExecutionGapRate: 9_999, expected: testMinute},
		{name: "largest interval at a full gap", interval: math.MaxInt64, minExecutionGapRate: BasisPointDenominator, expected: math.MaxInt64},
		{name: "largest interval at half a gap rounds up", interval: math.MaxInt64, minExecutionGapRate: 5_000, expected: math.MaxInt64/2 + 1},
		{name: "rate above the denominator overflows", interval: math.MaxInt64, minExecutionGapRate: BasisPointDenominator + 1, expectedError: ErrOverflow},
		{name: "largest rate overflows", interval: math.MaxInt64, minExecutionGapRate: math.MaxInt64, expectedError: ErrOverflow},
		{name: "largest rate of a short interval stays exact", interval: 2, minExecutionGapRate: math.MaxInt64, expected: 1844674407370956},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			minExecutionGap, err := CalculateMinExecutionGap(tt.interval, tt.minExecutionGapRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, minExecutionGap)
		})
	}
}

func TestCalculateNextExecutionTimestampWithGap(t *testing.T) {
	tests := []struct {
		name               string
		scheduledTimestamp int64
		currentTimestamp   int64
		interval           int64
		minExecutionGap    int64
		expected           int64
		expectedError      error
	}{
		{name: "no gap keeps CalculateNextExecutionTimestamp", scheduledTimestamp: 1000, currentTimestamp: 1050, minExecutionGap: 0, expected: 1060},
		{name: "gap of one second is the same", scheduledTimestamp: 1000, currentTimestamp: 1050, minExecutionGap: 1, expected: 1060},
		{name: "slot inside the gap is skipped", scheduledTimestamp: 1000, currentTimestamp: 1050, minExecutionGap: 30, expected: 1120},
		{name: "slot exactly at the gap is kept", scheduledTimestamp: 1000, currentTimestamp: 1030, minExecutionGap: 30, expected: 1060},
		{name: "on-time round with half-interval gap", scheduledTimestamp: 1000, currentTimestamp: 1000, minExecutionGap: 30, expected: 1060},
		{name: "gap of a full interval skips one slot", scheduledTimestamp: 1000, currentTimestamp: 1001, minExecutionGap: 60, expected: 1120},
		{name: "gap of a full interval on time keeps the next slot", scheduledTimestamp: 1000, currentTimestamp: 1000, minExecutionGap: 60, expected: 1060},
		{name: "gap above the interval skips several slots", scheduledTimestamp: 1000, currentTimestamp: 1000, minExecutionGap: 150, expected: 1180},
		{name: "slot one second past the gap is kept", scheduledTimestamp: 1000, currentTimestamp: 1029, minExecutionGap: 30, expected: 1060},
		{name: "slot one second inside the gap is skipped", scheduledTimestamp: 1000, currentTimestamp: 1031, minExecutionGap: 30, expected: 1120},
		// 09:00 UTC daily slot executed at 11:00 with a half-day gap: the next slot is 09:00 the next day.
		{name: "daily slot anchoring is kept", scheduledTimestamp: 9 * testHour, currentTimestamp: 11 * testHour, interval: testDay, minExecutionGap: testDay / 2, expected: testDay + 9*testHour},
		{name: "daily slot skipped by a long gap", scheduledTimestamp: 9 * testHour, currentTimestamp: 23 * testHour, interval: testDay, minExecutionGap: testDay / 2, expected: 2*testDay + 9*testHour},
		{name: "negative gap", scheduledTimestamp: 1000, currentTimestamp: 1000, minExecutionGap: -1, expectedError: ErrInvalidInput},
		{name: "smallest int64 gap", scheduledTimestamp: 1000, currentTimestamp: 1000, minExecutionGap: math.MinInt64, expectedError: ErrInvalidInput},
		{name: "gap ending at the largest int64 leaves no later slot", scheduledTimestamp: 0, currentTimestamp: math.MaxInt64 - 9, minExecutionGap: 10, expectedError: ErrOverflow},
		{name: "gap of one second at the largest int64 reaches the slot overflow", scheduledTimestamp: 0, currentTimestamp: math.MaxInt64, minExecutionGap: 1, expectedError: ErrOverflow},
		{name: "gap past the largest int64", scheduledTimestamp: 0, currentTimestamp: math.MaxInt64 - 8, minExecutionGap: 10, expectedError: ErrOverflow},
		{name: "largest gap from time zero", scheduledTimestamp: 0, currentTimestamp: 0, minExecutionGap: math.MaxInt64, expectedError: ErrOverflow},
		{name: "largest gap past time one", scheduledTimestamp: 0, currentTimestamp: 2, minExecutionGap: math.MaxInt64, expectedError: ErrOverflow},
		{name: "negative interval", scheduledTimestamp: 1000, currentTimestamp: 1000, interval: -1, minExecutionGap: 30, expectedError: ErrInvalidInput},
		{name: "negative current timestamp", scheduledTimestamp: 1000, currentTimestamp: -5, minExecutionGap: 0, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			interval := tt.interval
			if interval == 0 {
				interval = testMinute
			}

			nextExecutionTimestamp, err := CalculateNextExecutionTimestampWithGap(tt.scheduledTimestamp, tt.currentTimestamp, interval, tt.minExecutionGap)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, nextExecutionTimestamp)
		})
	}
}

func TestCalculateOutputPerAmountX128(t *testing.T) {
	tests := []struct {
		name          string
		amountOut     int64
		amountIn      int64
		expected      string
		expectedError error
	}{
		{name: "1:1 adds 2^128 per unit", amountOut: 1_000, amountIn: 1_000, expected: Q128().ToString()},
		{name: "no output", amountOut: 0, amountIn: 1_000, expected: "0"},
		{name: "rounds down", amountOut: 1, amountIn: 3, expected: "113427455640312821154458202477256070485"},
		{name: "largest output per unit", amountOut: math.MaxInt64, amountIn: 1, expected: "3138550867693340381577612344682894744587803114800249044992"},
		{name: "smallest output per largest input", amountOut: 1, amountIn: math.MaxInt64, expected: "36893488147419103236"},
		{name: "zero input", amountOut: 1, amountIn: 0, expectedError: ErrInvalidInput},
		{name: "negative input", amountOut: 1, amountIn: -1, expectedError: ErrInvalidInput},
		{name: "negative output", amountOut: -1, amountIn: 1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			delta, err := CalculateOutputPerAmountX128(tt.amountOut, tt.amountIn)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, delta.ToString())
		})
	}
}

func TestCalculateOwedAmount(t *testing.T) {
	// 997 output per 1000 input.
	acc := accPerUnit(997, 1_000)
	// 4 rounds of 10^12 output per unit of input.
	largeAcc := u256.Zero().Mul(Q128(), u256.NewUint(4_000_000_000_000))

	tests := []struct {
		name          string
		rate          int64
		endAccX128    *u256.Uint
		debtX128      *u256.Uint
		expected      string
		expectedError error
	}{
		{name: "rounds down", rate: 1_000, endAccX128: acc, debtX128: u256.Zero(), expected: "996"},
		{name: "nothing since the debt", rate: 1_000, endAccX128: acc, debtX128: acc, expected: "0"},
		{name: "zero rate", rate: 0, endAccX128: acc, debtX128: u256.Zero(), expected: "0"},
		{name: "negative rate", rate: -1, endAccX128: acc, debtX128: u256.Zero(), expected: "0"},
		{name: "partial unit rounds to zero", rate: 1, endAccX128: u256.Zero().Sub(Q128(), u256.One()), debtX128: u256.Zero(), expected: "0"},
		{name: "one unit per accumulator step", rate: 1, endAccX128: Q128(), debtX128: u256.Zero(), expected: "1"},
		{name: "only the delta since the debt", rate: 10, endAccX128: u256.Zero().Mul(Q128(), u256.NewUint(5)), debtX128: u256.Zero().Mul(Q128(), u256.NewUint(3)), expected: "20"},
		{name: "owed above int64 stays exact", rate: math.MaxInt64, endAccX128: u256.Zero().Mul(Q128(), u256.NewUint(4)), debtX128: u256.Zero(), expected: "36893488147419103228"},
		{name: "large values stay exact", rate: 1_000, endAccX128: largeAcc, debtX128: u256.Zero(), expected: "4000000000000000"},
		{name: "accumulator below the debt", rate: 1, endAccX128: u256.Zero(), debtX128: u256.One(), expectedError: ErrAccumulatorBackwards},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			owed, err := CalculateOwedAmount(tt.rate, tt.endAccX128, tt.debtX128)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, owed.ToString())
		})
	}
}

func TestCalculateOwedAmountProRata(t *testing.T) {
	tests := []struct {
		name      string
		amountIn  uint64
		amountOut uint64
		rates     []int64
	}{
		{name: "40/60 split", amountIn: 1_000, amountOut: 997, rates: []int64{400, 600}},
		{name: "three equal shares", amountIn: 999, amountOut: 1_000, rates: []int64{333, 333, 333}},
		{name: "uneven shares", amountIn: 1_001, amountOut: 3_333, rates: []int64{1, 500, 500}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			acc := accPerUnit(tt.amountOut, tt.amountIn)

			// Shares never exceed the round output and lose at most
			// one unit each to rounding.
			total := uint64(0)

			for _, rate := range tt.rates {
				owed, err := CalculateOwedAmount(rate, acc, u256.Zero())
				urequire.NoError(t, err)

				total += owed.Uint64()
			}

			uassert.True(t, total <= tt.amountOut)
			uassert.True(t, tt.amountOut-total <= uint64(len(tt.rates)))
		})
	}
}

func TestCalculatePayout(t *testing.T) {
	smallAcc := accPerUnit(997, 1_000)

	tests := []struct {
		name           string
		rate           int64
		endAccX128     *u256.Uint
		debtX128       *u256.Uint
		expectedPayout int64
		expectedError  error
	}{
		{name: "rounds down", rate: 1_000, endAccX128: smallAcc, debtX128: u256.Zero(), expectedPayout: 996},
		{name: "nothing owed", rate: 1_000, endAccX128: smallAcc, debtX128: smallAcc, expectedPayout: 0},
		{name: "zero rate", rate: 0, endAccX128: smallAcc, debtX128: u256.Zero(), expectedPayout: 0},
		{name: "partial unit rounds to zero", rate: 1, endAccX128: u256.Zero().Sub(Q128(), u256.One()), debtX128: u256.Zero(), expectedPayout: 0},
		{name: "only the delta since the debt", rate: 10, endAccX128: u256.Zero().Mul(Q128(), u256.NewUint(5)), debtX128: u256.Zero().Mul(Q128(), u256.NewUint(3)), expectedPayout: 20},
		{name: "owed of exactly the largest int64", rate: 1, endAccX128: u256.Zero().Mul(Q128(), u256.NewUint(math.MaxInt64)), debtX128: u256.Zero(), expectedPayout: math.MaxInt64},
		{name: "owed past the largest int64 overflows", rate: 1, endAccX128: u256.Zero().Mul(Q128(), u256.NewUint(math.MaxInt64+1)), debtX128: u256.Zero(), expectedError: ErrOverflow},
		{name: "accumulator below the debt", rate: 1, endAccX128: u256.Zero(), debtX128: u256.One(), expectedError: ErrAccumulatorBackwards},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			payout, err := CalculatePayout(tt.rate, tt.endAccX128, tt.debtX128)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				uassert.Equal(t, int64(0), payout)

				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedPayout, payout)
		})
	}
}

func TestCalculateDebtX128AfterPayout(t *testing.T) {
	// 1.6 units accrued to an order of 1000 per round.
	endAccX128 := accPerUnit(16, 10_000)

	tests := []struct {
		name          string
		rate          int64
		debtX128      *u256.Uint
		payout        int64
		expectedDebt  *u256.Uint
		expectedError error
	}{
		{name: "no payout keeps the debt", rate: 1_000, debtX128: u256.One(), payout: 0, expectedDebt: u256.One()},
		{name: "moves by the paid share, rounded up", rate: 1_000, debtX128: u256.Zero(), payout: 1, expectedDebt: u256.MulDivRoundingUp(Q128(), u256.One(), u256.NewUint(1_000))},
		{name: "adds to the previous debt", rate: 3, debtX128: Q128(), payout: 6, expectedDebt: u256.Zero().Mul(Q128(), u256.NewUint(3))},
		{name: "zero rate", rate: 0, debtX128: u256.Zero(), payout: 1, expectedError: ErrInvalidInput},
		{name: "negative payout", rate: 1, debtX128: u256.Zero(), payout: -1, expectedError: ErrInvalidInput},
		{name: "past 2^256 overflows", rate: 1, debtX128: u256.Zero().Not(u256.Zero()), payout: 1, expectedError: ErrOverflow},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			debt, err := CalculateDebtX128AfterPayout(tt.rate, tt.debtX128, tt.payout)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				uassert.True(t, debt == nil)

				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedDebt.ToString(), debt.ToString())
		})
	}

	t.Run("keeps the remainder owed without passing the accumulator", func(t *testing.T) {
		payout, err := CalculatePayout(1_000, endAccX128, u256.Zero())
		urequire.NoError(t, err)
		uassert.Equal(t, int64(1), payout)

		debt, err := CalculateDebtX128AfterPayout(1_000, u256.Zero(), payout)
		urequire.NoError(t, err)
		uassert.True(t, debt.Lte(endAccX128))

		// 0.6 stays owed; another 1.6 pays 2.
		nextEndAccX128 := u256.Zero().Add(endAccX128, endAccX128)

		payout, err = CalculatePayout(1_000, nextEndAccX128, debt)
		urequire.NoError(t, err)
		uassert.Equal(t, int64(2), payout)
	})
}
