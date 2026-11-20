package impl

import (
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"
)

func pow2(n uint) *u256.Uint {
	return u256.Zero().Lsh(u256.One(), n)
}

func TestSqrtUint256(t *testing.T) {
	tests := []struct {
		name     string
		x        *u256.Uint
		expected *u256.Uint
	}{
		{name: "zero", x: u256.Zero(), expected: u256.Zero()},
		{name: "one", x: u256.One(), expected: u256.One()},
		{name: "three", x: u256.NewUint(3), expected: u256.One()},
		{name: "four", x: u256.NewUint(4), expected: u256.NewUint(2)},
		{name: "perfect square below the next", x: u256.NewUint(99), expected: u256.NewUint(9)},
		{name: "2^192", x: pow2(192), expected: pow2(96)},
		{name: "2^254", x: pow2(254), expected: pow2(127)},
		{name: "2^255 + 1", x: u256.Zero().Add(pow2(255), u256.One()), expected: u256.MustFromDecimal("240615969168004511545033772477625056927")},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected.ToString(), sqrtUint256(tt.x).ToString())
		})
	}
}

func TestCalculateSqrtPriceLimitX96(t *testing.T) {
	minSqrtPrice := minSqrtRatioPlusOne
	maxSqrtPrice := maxSqrtRatioMinusOne
	q96 := pow2(96).ToString()

	tests := []struct {
		name       string
		limitX128  *u256.Uint
		fee        uint32
		zeroForOne bool
		expected   string // "" checks the comparison instead
		cmpQ96     int    // sign of the result against 2^96 when expected is ""
	}{
		// A rate of 1 without a fee is the price at tick 0, both ways.
		{name: "rate 1 selling token0", limitX128: pow2(128), fee: 0, zeroForOne: true, expected: q96},
		{name: "rate 1 selling token1", limitX128: pow2(128), fee: 0, zeroForOne: false, expected: q96},
		// The fee moves the limit price against the pool's direction.
		{name: "fee raises the floor selling token0", limitX128: pow2(128), fee: 3000, zeroForOne: true, cmpQ96: 1},
		{name: "fee lowers the cap selling token1", limitX128: pow2(128), fee: 3000, zeroForOne: false, cmpQ96: -1},
		// High prices take the shifted root and stay exact.
		{name: "price 2^108 selling token0", limitX128: pow2(236), fee: 0, zeroForOne: true, expected: pow2(150).ToString()},
		{name: "price 2^-108 selling token1", limitX128: pow2(236), fee: 0, zeroForOne: false, expected: pow2(42).ToString()},
		// Limits beyond the pool's range clamp to its bounds.
		{name: "no limit selling token0", limitX128: u256.Zero(), zeroForOne: true, expected: minSqrtPrice},
		{name: "no limit selling token1", limitX128: u256.Zero(), zeroForOne: false, expected: maxSqrtPrice},
		{name: "tiny limit selling token0", limitX128: u256.One(), fee: 0, zeroForOne: true, expected: minSqrtPrice},
		{name: "tiny limit selling token1", limitX128: u256.One(), fee: 3000, zeroForOne: false, expected: maxSqrtPrice},
		{name: "huge limit selling token0", limitX128: pow2(255), fee: 3000, zeroForOne: true, expected: maxSqrtPrice},
		{name: "huge limit selling token1", limitX128: pow2(255), fee: 3000, zeroForOne: false, expected: minSqrtPrice},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			actual := calculateSqrtPriceLimitX96(tt.limitX128, tt.fee, tt.zeroForOne)
			if tt.expected != "" {
				uassert.Equal(t, tt.expected, actual.ToString())
				return
			}

			uassert.Equal(t, tt.cmpQ96, actual.Cmp(pow2(96)))
		})
	}
}

// The limit never loosens: selling at the limit price, net of the pool fee,
// returns at least the limit rate.
func TestCalculateSqrtPriceLimitX96RoundsTowardTheLimit(t *testing.T) {
	q64 := pow2(64)
	q128 := pow2(128)
	feeDenominator := u256.NewUint(poolFeeDenominator)

	for _, fee := range []uint32{100, 500, 3000, 10000} {
		feeComplement := u256.NewUint(poolFeeDenominator - uint64(fee))

		for _, limitX128 := range []*u256.Uint{u256.NewUint(12345), pow2(100), u256.MustFromDecimal("340282366920938463463374607431768211457"), pow2(160)} {
			// Selling token0: rate = P*(1-fee), P = sqrt^2/2^192.
			sqrtPrice := calculateSqrtPriceLimitX96(limitX128, fee, true)
			priceX128 := u256.MulDiv(sqrtPrice, sqrtPrice, q64)
			rateX128 := u256.MulDiv(priceX128, feeComplement, feeDenominator)
			uassert.True(t, rateX128.Gte(limitX128), "selling token0 at the limit must reach the rate")

			// Selling token1: rate = (1-fee)/P.
			sqrtPrice = calculateSqrtPriceLimitX96(limitX128, fee, false)
			priceX128 = u256.MulDivRoundingUp(sqrtPrice, sqrtPrice, q64)
			rateX128 = u256.MulDiv(u256.MulDiv(q128, q128, priceX128), feeComplement, feeDenominator)
			// The cap is rounded down, so the rate may only exceed the limit,
			// up to the precision of the Q128 price.
			uassert.True(t, rateX128.Add(rateX128, u256.NewUint(2)).Gte(limitX128), "selling token1 at the limit must reach the rate")
		}
	}
}

func TestIsStalePriceLimit(t *testing.T) {
	limit := pdca.NewPairPriceLimit(u256.One(), 1_000)

	tests := []struct {
		name             string
		maxLimitAge      int64
		currentTimestamp int64
		expected         bool
		expectedError    bool
	}{
		{name: "just set", maxLimitAge: 60, currentTimestamp: 1_000},
		{name: "at the maximum age", maxLimitAge: 60, currentTimestamp: 1_060},
		{name: "past the maximum age", maxLimitAge: 60, currentTimestamp: 1_061, expected: true},
		{name: "zero age is invalid", maxLimitAge: 0, currentTimestamp: 1_000, expectedError: true},
		{name: "negative age is invalid", maxLimitAge: -1, currentTimestamp: 1_000, expectedError: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			stale, err := isStalePriceLimit(limit, tt.maxLimitAge, tt.currentTimestamp)
			if tt.expectedError {
				uassert.Error(t, err)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, stale)
		})
	}
}
