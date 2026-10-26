package dca

import (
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

func TestNextExecutionAfter(t *testing.T) {
	tests := []struct {
		name        string
		scheduledAt int64
		now         int64
		interval    int64
		expected    int64
	}{
		{name: "on time", scheduledAt: 1000, now: 1000, interval: 60, expected: 1060},
		{name: "slightly late keeps cadence", scheduledAt: 1000, now: 1030, interval: 60, expected: 1060},
		{name: "exactly one slot late", scheduledAt: 1000, now: 1060, interval: 60, expected: 1120},
		{name: "several slots late skips missed slots", scheduledAt: 1000, now: 1210, interval: 60, expected: 1240},
		{name: "early call is defensive", scheduledAt: 1000, now: 990, interval: 60, expected: 1060},
		{name: "daily interval", scheduledAt: 0, now: testDay*3 + 1, interval: testDay, expected: testDay * 4},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, NextExecutionAfter(tt.scheduledAt, tt.now, tt.interval))
		})
	}
}

func TestExecutionGap(t *testing.T) {
	tests := []struct {
		name          string
		interval      int64
		gapBps        int64
		expected      int64
		expectedError error
	}{
		{name: "half an interval", interval: testMinute, gapBps: 5_000, expected: 30},
		{name: "no gap", interval: testMinute, gapBps: 0, expected: 0},
		{name: "full interval", interval: testDay, gapBps: BpsDenominator, expected: testDay},
		{name: "rounds up", interval: testMinute, gapBps: 1, expected: 1},
		{name: "negative interval", interval: -1, gapBps: 1, expectedError: ErrInvalidInput},
		{name: "negative gap", interval: testMinute, gapBps: -1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			gap, err := ExecutionGap(tt.interval, tt.gapBps)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, gap)
		})
	}
}

func TestNextExecutionSlot(t *testing.T) {
	tests := []struct {
		name        string
		scheduledAt int64
		now         int64
		minGap      int64
		expected    int64
	}{
		{name: "no gap keeps NextExecutionAfter", scheduledAt: 1000, now: 1050, minGap: 0, expected: 1060},
		{name: "gap of one second is the same", scheduledAt: 1000, now: 1050, minGap: 1, expected: 1060},
		{name: "slot inside the gap is skipped", scheduledAt: 1000, now: 1050, minGap: 30, expected: 1120},
		{name: "slot exactly at the gap is kept", scheduledAt: 1000, now: 1030, minGap: 30, expected: 1060},
		{name: "on-time round with half-interval gap", scheduledAt: 1000, now: 1000, minGap: 30, expected: 1060},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, NextExecutionSlot(tt.scheduledAt, tt.now, testMinute, tt.minGap))
		})
	}
}

func TestTickDeviation(t *testing.T) {
	tests := []struct {
		name     string
		a        int32
		b        int32
		expected int64
	}{
		{name: "same tick", a: 5, b: 5, expected: 0},
		{name: "below", a: -100, b: 100, expected: 200},
		{name: "above", a: 100, b: -100, expected: 200},
		{name: "full tick range", a: 887_272, b: -887_272, expected: 1_774_544},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, TickDeviation(tt.a, tt.b))
		})
	}
}

func TestCreationFee(t *testing.T) {
	tests := []struct {
		name          string
		total         int64
		feeBps        int64
		expected      int64
		expectedError error
	}{
		{name: "zero fee", total: 1_000_000, feeBps: 0, expected: 0},
		{name: "exact", total: 1_000_000, feeBps: 30, expected: 3_000},
		{name: "rounds up", total: 1_001, feeBps: 30, expected: 4},
		{name: "tiny order still pays one unit", total: 1, feeBps: 1, expected: 1},
		{name: "max fee 10%", total: 3_000, feeBps: 1_000, expected: 300},
		{name: "zero total", total: 0, feeBps: 1_000, expected: 0},
		{name: "negative total", total: -1, feeBps: 10, expectedError: ErrInvalidInput},
		{name: "negative fee", total: 10, feeBps: -1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			fee, err := CreationFee(tt.total, tt.feeBps)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, fee)
		})
	}
}

func TestExecutionFee(t *testing.T) {
	tests := []struct {
		name          string
		amountIn      int64
		feeBps        int64
		expected      int64
		expectedError error
	}{
		{name: "zero fee", amountIn: 1_000, feeBps: 0, expected: 0},
		{name: "max fee", amountIn: 1_000, feeBps: 50, expected: 5},
		{name: "rounds down", amountIn: 199, feeBps: 50, expected: 0},
		{name: "one unit", amountIn: 200, feeBps: 50, expected: 1},
		{name: "negative input", amountIn: -1, feeBps: 50, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			fee, err := ExecutionFee(tt.amountIn, tt.feeBps)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, fee)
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
		{name: "overflow", amountOutMin: MaxInt64, amountIn: MaxInt64, expectedAmountIn: 1, expectedError: ErrOverflow},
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

func TestAccumulatorDelta(t *testing.T) {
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
			delta, err := AccumulatorDelta(tt.amountOut, tt.amountIn)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, delta.ToString())
		})
	}
}

func TestOwedOutput(t *testing.T) {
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
			owed, err := OwedOutput(tt.rate, tt.endAccX128, tt.debtX128)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, owed.ToString())
		})
	}
}

func TestOwedOutputProRata(t *testing.T) {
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
				owed, err := OwedOutput(rate, acc, u256.Zero())
				urequire.NoError(t, err)
				total += owed.Uint64()
			}

			uassert.True(t, total <= tt.amountOut)
			uassert.True(t, tt.amountOut-total <= uint64(len(tt.rates)))
		})
	}
}

func TestSettle(t *testing.T) {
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
		expectedSettled   bool
		expectedDebtAtEnd bool
		expectedError     error
	}{
		{
			name:              "small output is paid exactly",
			rate:              1_000,
			endAccX128:        smallAcc,
			debtX128:          u256.Zero(),
			expectedPayout:    996,
			expectedSettled:   true,
			expectedDebtAtEnd: true,
		},
		{
			name:              "oversized output pays one transfer",
			rate:              4,
			endAccX128:        oversizedAcc,
			debtX128:          u256.Zero(),
			expectedPayout:    MaxInt64,
			expectedSettled:   false,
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
			payout, debt, settled, err := Settle(tt.rate, tt.endAccX128, tt.debtX128)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedPayout, payout)
			uassert.Equal(t, tt.expectedSettled, settled)
			uassert.Equal(t, tt.expectedDebtAtEnd, debt.Eq(tt.endAccX128))
			uassert.True(t, debt.Lte(tt.endAccX128))
		})
	}
}

func TestSettleUntilDone(t *testing.T) {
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

			owed, err := OwedOutput(tt.rate, acc, u256.Zero())
			urequire.NoError(t, err)

			paid := u256.Zero()
			debt := u256.Zero()
			settled := false
			for i := 0; i < tt.maxCalls && !settled; i++ {
				var payout int64
				payout, debt, settled, err = Settle(tt.rate, acc, debt)
				urequire.NoError(t, err)
				paid = u256.Zero().Add(paid, u256.NewUint(uint64(payout)))
			}

			uassert.True(t, settled)
			uassert.True(t, paid.Lte(owed), "paid more than accrued")
			dust := u256.Zero().Sub(owed, paid)
			uassert.True(t, dust.Lte(u256.NewUint(tt.maxDust)), "lost more than rounding dust")
		})
	}
}
