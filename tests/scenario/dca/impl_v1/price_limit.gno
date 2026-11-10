package impl

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	bptree "gno.land/p/nt/bptree/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/pool"
)

// Pair price limits.
//
// A pair direction (inputToken -> outputToken) trades only with a price limit
// set by the DCA manager: minOutputPerInputX128, the least pool output, in raw
// outputToken units before the execution fee, per raw inputToken unit, in Q128.
//
// Every quote and swap of the pair passes it to the pool as sqrtPriceLimitX96,
// after removing the pool's fee tier, so that:
//   - each unit of input is filled at a marginal rate of at least the limit,
//     which bounds what a round can lose to a moved pool price,
//     even when the keeper passes a loose amountOutMin;
//   - the pool walks ticks only between its current price and the limit,
//     which bounds the gas of a quote or a round on a pool without enough
//     liquidity near its price.
//
// A pool whose price is already past the limit is ineligible: it would have
// to sell at a worse rate than the limit from the first unit.

// Sqrt price bounds a swap price limit is clamped to; the pool requires
// a limit strictly inside (MIN_SQRT_RATIO, MAX_SQRT_RATIO).
const (
	minSqrtRatioPlusOne  = "4295128740"
	maxSqrtRatioMinusOne = "1461446703485210103287273052203988822378723970341"
)

// poolFeeDenominator is the denominator of pool fee tiers (3000 is 0.3%).
const poolFeeDenominator uint64 = 1_000_000

const (
	reasonNoPriceLimit    = "no price limit for the pair"
	reasonPricePastLimit  = "pool price is past the pair price limit"
	reasonPoolPriceAbsent = "pool price unavailable"
)

// getPairPriceLimit returns the price limit of selling inputToken for
// outputToken, or nil if none is set.
func getPairPriceLimit(pairPriceLimits *bptree.BPTree, inputToken string, outputToken string) *pdca.PairPriceLimit {
	value := pairPriceLimits.Get(pdca.PairKey(inputToken, outputToken))
	if value == nil {
		return nil
	}

	return value.(*pdca.PairPriceLimit)
}

// calculateSqrtPriceLimitX96 converts minOutputPerInputX128 into the sqrt
// price limit of a swap on a pool of fee tier fee in the given direction,
// clamped to the range the pool accepts.
//
// The pool takes its fee from the input, so the marginal rate of a unit of
// input is P*(1-fee) selling token0 (P = token1 per token0) and (1-fee)/P
// selling token1. Requiring that rate to stay at or above L gives:
//
//	zeroForOne: P >= L/(1-fee), a lower bound, rounded up
//	oneForZero: P <= (1-fee)/L, an upper bound, rounded down
//
// so the rounding never loosens the limit.
func calculateSqrtPriceLimitX96(minOutputPerInputX128 *u256.Uint, fee uint32, zeroForOne bool) *u256.Uint {
	minSqrtPrice := u256.MustFromDecimal(minSqrtRatioPlusOne)
	maxSqrtPrice := u256.MustFromDecimal(maxSqrtRatioMinusOne)

	if minOutputPerInputX128.IsZero() {
		// No output floor: the bound the pool never reaches.
		if zeroForOne {
			return minSqrtPrice
		}

		return maxSqrtPrice
	}

	feeDenominator := u256.NewUint(poolFeeDenominator)
	feeComplement := u256.NewUint(poolFeeDenominator - uint64(fee))

	var priceX128 *u256.Uint

	if zeroForOne {
		// priceX128 = L_X128 / (1-fee), rounded up.
		if minOutputPerInputX128.BitLen() > 250 {
			return maxSqrtPrice
		}

		priceX128 = u256.MulDivRoundingUp(minOutputPerInputX128, feeDenominator, feeComplement)
	} else {
		// priceX128 = (2^256 / L_X128) * (1-fee), rounded down.
		if minOutputPerInputX128.Lt(u256.NewUint(2)) {
			return maxSqrtPrice
		}

		q128 := u256.One().Lsh(u256.One(), 128)
		inverseX128 := u256.MulDiv(q128, q128, minOutputPerInputX128)
		priceX128 = u256.MulDiv(inverseX128, feeComplement, feeDenominator)
	}

	sqrtPriceX96 := sqrtX128ToSqrtX96(priceX128, zeroForOne)

	if sqrtPriceX96.Lt(minSqrtPrice) {
		return minSqrtPrice
	}

	if sqrtPriceX96.Gt(maxSqrtPrice) {
		return maxSqrtPrice
	}

	return sqrtPriceX96
}

// sqrtX128ToSqrtX96 returns sqrt(priceX128 / 2^128) * 2^96,
// that is sqrt(priceX128 * 2^64), rounded up when roundUp is set.
// A priceX128 too large to shift by 64 bits is shifted by 64-2k bits and the
// root by k bits instead, which keeps the result within one part in 2^96.
func sqrtX128ToSqrtX96(priceX128 *u256.Uint, roundUp bool) *u256.Uint {
	k := uint(0)
	if bitLen := priceX128.BitLen() + 64; bitLen > 255 {
		k = uint(bitLen-255+1) / 2
	}

	var value *u256.Uint
	if 2*k <= 64 {
		value = u256.Zero().Lsh(priceX128, 64-2*k)
	} else {
		value = u256.Zero().Rsh(priceX128, 2*k-64)
	}

	root := sqrtUint256(value)

	if roundUp && !u256.Zero().Mul(root, root).Eq(value) {
		root = u256.Zero().Add(root, u256.One())
	}

	return u256.Zero().Lsh(root, k)
}

// sqrtUint256 returns floor(sqrt(x)) by Newton's method.
func sqrtUint256(x *u256.Uint) *u256.Uint {
	if x.IsZero() {
		return u256.Zero()
	}

	// Start above the root: 2^ceil(bitLen/2).
	z := u256.Zero().Lsh(u256.One(), uint((x.BitLen()+1)/2))

	for {
		// next = (z + x/z) / 2
		next := u256.Zero().Add(z, u256.Zero().Div(x, z))
		next = next.Rsh(next, 1)

		if next.Gte(z) {
			return z
		}

		z = next
	}
}

// poolSqrtPriceLimit returns the sqrt price limit of selling on poolPath under
// limit, or why the pool cannot trade under it.
func poolSqrtPriceLimit(poolPath string, fee uint32, zeroForOne bool, limit *pdca.PairPriceLimit) (string, string) {
	if limit == nil {
		return "", reasonNoPriceLimit
	}

	currentSqrtPrice, err := pool.GetSlot0SqrtPriceX96(poolPath)
	if err != nil {
		return "", reasonPoolPriceAbsent
	}

	current, err := u256.FromDecimal(currentSqrtPrice)
	if err != nil {
		return "", reasonPoolPriceAbsent
	}

	sqrtPriceLimit := calculateSqrtPriceLimitX96(limit.MinOutputPerInputX128(), fee, zeroForOne)

	// The pool requires the limit strictly on the side the price moves to.
	if zeroForOne && !sqrtPriceLimit.Lt(current) {
		return "", reasonPricePastLimit
	}

	if !zeroForOne && !sqrtPriceLimit.Gt(current) {
		return "", reasonPricePastLimit
	}

	return sqrtPriceLimit.ToString(), ""
}

// parseMinOutputPerInputX128 parses a decimal Q128 price limit.
func parseMinOutputPerInputX128(value string) (*u256.Uint, error) {
	parsed, err := u256.FromDecimal(value)
	if err != nil {
		return nil, makeErrorWithDetails(errInvalidPriceLimit, ufmt.Sprintf("minOutputPerInputX128(%s): %s", value, err.Error()))
	}

	return parsed, nil
}
