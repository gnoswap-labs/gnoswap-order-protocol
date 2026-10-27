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
		{name: "zero interval", scheduledTimestamp: 1000, currentTimestamp: 1000, interval: 0, expectedError: ErrInvalidInput},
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

func TestCalculateProtocolFeeAmount(t *testing.T) {
	tests := []struct {
		name            string
		amount          int64
		protocolFeeRate int64
		expected        int64
		expectedError   error
	}{
		{name: "zero rate", amount: 1_000, protocolFeeRate: 0, expected: 0},
		{name: "zero amount", amount: 0, protocolFeeRate: 30, expected: 0},
		{name: "rounds down", amount: 999, protocolFeeRate: 30, expected: 2},
		{name: "exact", amount: 10_000, protocolFeeRate: 30, expected: 30},
		{name: "full rate", amount: 1_000, protocolFeeRate: MaxProtocolFeeRate, expected: 1_000},
		{name: "large amount stays exact", amount: math.MaxInt64, protocolFeeRate: 5_000, expected: math.MaxInt64 / 2},
		{name: "negative amount", amount: -1, protocolFeeRate: 30, expectedError: ErrInvalidInput},
		{name: "rate above maximum", amount: 1_000, protocolFeeRate: MaxProtocolFeeRate + 1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			protocolFeeAmount, err := CalculateProtocolFeeAmount(tt.amount, tt.protocolFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, protocolFeeAmount)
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
		minExecutionGap    int64
		expected           int64
	}{
		{name: "no gap keeps CalculateNextExecutionTimestamp", scheduledTimestamp: 1000, currentTimestamp: 1050, minExecutionGap: 0, expected: 1060},
		{name: "gap of one second is the same", scheduledTimestamp: 1000, currentTimestamp: 1050, minExecutionGap: 1, expected: 1060},
		{name: "slot inside the gap is skipped", scheduledTimestamp: 1000, currentTimestamp: 1050, minExecutionGap: 30, expected: 1120},
		{name: "slot exactly at the gap is kept", scheduledTimestamp: 1000, currentTimestamp: 1030, minExecutionGap: 30, expected: 1060},
		{name: "on-time round with half-interval gap", scheduledTimestamp: 1000, currentTimestamp: 1000, minExecutionGap: 30, expected: 1060},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			nextExecutionTimestamp, err := CalculateNextExecutionTimestampWithGap(tt.scheduledTimestamp, tt.currentTimestamp, testMinute, tt.minExecutionGap)
			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, nextExecutionTimestamp)
		})
	}
}

func TestCalculateTickDeviation(t *testing.T) {
	tests := []struct {
		name     string
		tickA    int32
		tickB    int32
		expected int64
	}{
		{name: "same tick", tickA: 5, tickB: 5, expected: 0},
		{name: "below", tickA: -100, tickB: 100, expected: 200},
		{name: "above", tickA: 100, tickB: -100, expected: 200},
		{name: "full tick range", tickA: 887_272, tickB: -887_272, expected: 1_774_544},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, CalculateTickDeviation(tt.tickA, tt.tickB))
		})
	}
}

func TestCalculateCreationFeeAmount(t *testing.T) {
	tests := []struct {
		name            string
		orderAmount     int64
		creationFeeRate int64
		expected        int64
		expectedError   error
	}{
		{name: "zero fee", orderAmount: 1_000_000, creationFeeRate: 0, expected: 0},
		{name: "exact", orderAmount: 1_000_000, creationFeeRate: 30, expected: 3_000},
		{name: "rounds up", orderAmount: 1_001, creationFeeRate: 30, expected: 4},
		{name: "tiny order still pays one unit", orderAmount: 1, creationFeeRate: 1, expected: 1},
		{name: "max fee 10%", orderAmount: 3_000, creationFeeRate: 1_000, expected: 300},
		{name: "zero orderAmount", orderAmount: 0, creationFeeRate: 1_000, expected: 0},
		{name: "negative orderAmount", orderAmount: -1, creationFeeRate: 10, expectedError: ErrInvalidInput},
		{name: "negative fee", orderAmount: 10, creationFeeRate: -1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			creationFeeAmount, err := CalculateCreationFeeAmount(tt.orderAmount, tt.creationFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, creationFeeAmount)
		})
	}
}

func TestCalculateExecutionFeeAmount(t *testing.T) {
	tests := []struct {
		name             string
		executedAmountIn int64
		executionFeeRate int64
		expected         int64
		expectedError    error
	}{
		{name: "zero fee", executedAmountIn: 1_000, executionFeeRate: 0, expected: 0},
		{name: "max fee", executedAmountIn: 1_000, executionFeeRate: 50, expected: 5},
		{name: "rounds down", executedAmountIn: 199, executionFeeRate: 50, expected: 0},
		{name: "one unit", executedAmountIn: 200, executionFeeRate: 50, expected: 1},
		{name: "negative input", executedAmountIn: -1, executionFeeRate: 50, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionFeeAmount, err := CalculateExecutionFeeAmount(tt.executedAmountIn, tt.executionFeeRate)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, executionFeeAmount)
		})
	}
}

func TestScaleAmountOutMin(t *testing.T) {
	tests := []struct {
		name             string
		amountOutMin     int64
		amountIn         int64
		expectedAmountIn int64
		expected         int64
		expectedError    error
	}{
		{name: "disabled floor", amountOutMin: 0, amountIn: 2_000, expectedAmountIn: 1_000, expected: 0},
		{name: "unscaled when expected is zero", amountOutMin: 900, amountIn: 2_000, expectedAmountIn: 0, expected: 900},
		{name: "same input", amountOutMin: 900, amountIn: 1_000, expectedAmountIn: 1_000, expected: 900},
		{name: "input grew", amountOutMin: 900, amountIn: 2_000, expectedAmountIn: 1_000, expected: 1_800},
		{name: "input shrank rounds up", amountOutMin: 999, amountIn: 1_000, expectedAmountIn: 3_000, expected: 333},
		{name: "input shrank with remainder", amountOutMin: 1_000, amountIn: 1_000, expectedAmountIn: 3_000, expected: 334},
		{name: "overflow", amountOutMin: math.MaxInt64, amountIn: math.MaxInt64, expectedAmountIn: 1, expectedError: ErrOverflow},
		{name: "negative input", amountOutMin: 1, amountIn: -1, expectedAmountIn: 1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			scaled, err := ScaleAmountOutMin(tt.amountOutMin, tt.amountIn, tt.expectedAmountIn)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, scaled)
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
		{name: "zero input", amountOut: 1, amountIn: 0, expectedError: ErrInvalidInput},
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

func TestCalculatePayoutAndDebt(t *testing.T) {
	smallAcc := accPerUnit(997, 1_000)
	// 4 rounds of 2^62 output per unit of input with rate 4: 2^66 owed.
	oversizedAcc := u256.Zero().Mul(u256.Zero().Lsh(u256.One(), 62), Q128())
	oversizedAcc = u256.Zero().Mul(oversizedAcc, u256.NewUint(4))

	tests := []struct {
		name              string
		rate              int64
		endAccX128        *u256.Uint
		debtX128          *u256.Uint
		expectedPayout    int64
		expectedFullyPaid bool
		expectedDebtAtEnd bool
		expectedError     error
	}{
		{
			name:              "small output is paid exactly",
			rate:              1_000,
			endAccX128:        smallAcc,
			debtX128:          u256.Zero(),
			expectedPayout:    996,
			expectedFullyPaid: true,
			expectedDebtAtEnd: true,
		},
		{
			name:              "oversized output pays one transfer",
			rate:              4,
			endAccX128:        oversizedAcc,
			debtX128:          u256.Zero(),
			expectedPayout:    math.MaxInt64,
			expectedFullyPaid: false,
			expectedDebtAtEnd: false,
		},
		{
			name:          "accumulator below the debt",
			rate:          1,
			endAccX128:    u256.Zero(),
			debtX128:      u256.One(),
			expectedError: ErrAccumulatorBackwards,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			payout, debt, isFullyPaid, err := CalculatePayoutAndDebt(tt.rate, tt.endAccX128, tt.debtX128)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedPayout, payout)
			uassert.Equal(t, tt.expectedFullyPaid, isFullyPaid)
			uassert.Equal(t, tt.expectedDebtAtEnd, debt.Eq(tt.endAccX128))
			uassert.True(t, debt.Lte(tt.endAccX128))
		})
	}
}

func TestCalculatePayoutAndDebtUntilFullyPaid(t *testing.T) {
	tests := []struct {
		name        string
		rate        int64
		perUnitBits uint
		maxCalls    int
		maxDust     uint64
	}{
		{name: "output of 2^66 over several transfers", rate: 4, perUnitBits: 62, maxCalls: 10, maxDust: 16},
		{name: "output of 2^64 over a few transfers", rate: 1, perUnitBits: 62, maxCalls: 4, maxDust: 4},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			acc := u256.Zero().Mul(u256.Zero().Lsh(u256.One(), tt.perUnitBits), Q128())
			acc = u256.Zero().Mul(acc, u256.NewUint(4))

			owed, err := CalculateOwedAmount(tt.rate, acc, u256.Zero())
			urequire.NoError(t, err)

			paid := u256.Zero()
			debt := u256.Zero()
			isFullyPaid := false
			for i := 0; i < tt.maxCalls && !isFullyPaid; i++ {
				var payout int64
				payout, debt, isFullyPaid, err = CalculatePayoutAndDebt(tt.rate, acc, debt)
				urequire.NoError(t, err)
				paid = u256.Zero().Add(paid, u256.NewUint(uint64(payout)))
			}

			uassert.True(t, isFullyPaid)
			uassert.True(t, paid.Lte(owed), "paid more than accrued")
			dust := u256.Zero().Sub(owed, paid)
			uassert.True(t, dust.Lte(u256.NewUint(tt.maxDust)), "lost more than rounding dust")
		})
	}
}
