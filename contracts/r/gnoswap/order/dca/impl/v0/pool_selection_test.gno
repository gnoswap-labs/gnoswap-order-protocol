package impl

import (
	"strings"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/pool"
)

func TestGetCandidatePools(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	bazPool := ensurePool(cur, testBarPath, testBazPath, testFee500, "1000000")

	tests := []struct {
		name        string
		inputToken  string
		outputToken string
		expected    string
	}{
		{name: "pools by fee tier", inputToken: testFooPath, outputToken: testBarPath, expected: shallowPool + "," + deepPool},
		{name: "reverse direction shares the pools", inputToken: testBarPath, outputToken: testFooPath, expected: shallowPool + "," + deepPool},
		{name: "single pool", inputToken: testBazPath, outputToken: testBarPath, expected: bazPool},
		{name: "no pool", inputToken: testFooPath, outputToken: testBazPath, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			poolPaths := []string{}

			for _, candidate := range getCandidatePools(newTestWhitelist(testStackPoolPaths()...), tt.inputToken, tt.outputToken) {
				uassert.False(t, candidate.isQuoted, "candidates start unquoted")
				uassert.True(t, candidate.isEligible(), "candidates start eligible")
				poolPaths = append(poolPaths, candidate.poolPath)
			}

			uassert.Equal(t, tt.expected, strings.Join(poolPaths, ","))
		})
	}
}

func TestSelectPool(cur realm, t *testing.T) {
	ensureStack(cur)
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	bazPool := ensurePool(cur, testBarPath, testBazPath, testFee500, "1000000")

	tests := []struct {
		name               string
		inputToken         string
		outputToken        string
		amountIn           int64
		quoteAll           bool
		expectedPool       string // "" when none can fill the round
		expectedCandidates int
		expectQuoted       bool
		expectedReason     string // of every ineligible candidate
	}{
		{name: "no pool", inputToken: testFooPath, outputToken: testBazPath, amountIn: 1000, expectedCandidates: 0},
		{name: "single pool is used without a quote", inputToken: testBazPath, outputToken: testBarPath, amountIn: 1000, expectedPool: bazPool, expectedCandidates: 1, expectQuoted: false},
		{name: "single pool quoted on request", inputToken: testBazPath, outputToken: testBarPath, amountIn: 1000, quoteAll: true, expectedPool: bazPool, expectedCandidates: 1, expectQuoted: true},
		{name: "deep pool wins over the lower fee", inputToken: testFooPath, outputToken: testBarPath, amountIn: 10_000, expectedPool: deepPool, expectedCandidates: 2, expectQuoted: true},
		{name: "reverse direction", inputToken: testBarPath, outputToken: testFooPath, amountIn: 10_000, expectedPool: deepPool, expectedCandidates: 2, expectQuoted: true},
		{name: "thin pool cannot fill a large round", inputToken: testFooPath, outputToken: testBarPath, amountIn: 1_000_000, expectedPool: deepPool, expectedCandidates: 2, expectQuoted: true, expectedReason: "quote consumed"},
		{name: "no pool fills a huge round", inputToken: testFooPath, outputToken: testBarPath, amountIn: 10_000_000_000_000, expectedCandidates: 2, expectedReason: "quote consumed"},
		{name: "dust input buys nothing", inputToken: testFooPath, outputToken: testBarPath, amountIn: 1, expectedCandidates: 2, expectedReason: "no output"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			selectedPool, candidates := selectPool(newTestWhitelist(testStackPoolPaths()...), testLoosePriceLimit(), 0, defaultMaxPairPriceLimitAge, tt.inputToken, tt.outputToken, tt.amountIn, tt.quoteAll)

			uassert.Equal(t, tt.expectedCandidates, len(candidates))

			if tt.expectedPool == "" {
				uassert.True(t, selectedPool == nil, "no pool must be selected")
			} else {
				uassert.Equal(t, tt.expectedPool, selectedPool.poolPath)
				uassert.Equal(t, tt.expectQuoted, selectedPool.isQuoted)
			}

			// The selection is the first candidate, in fee order,
			// with the most output: ties keep the lower fee.
			var best *poolCandidate

			for _, candidate := range candidates {
				if !candidate.isEligible() {
					uassert.True(t, strings.Contains(candidate.ineligibleReason, tt.expectedReason), candidate.ineligibleReason)
					uassert.False(t, candidate.isQuoted)

					continue
				}

				if candidate.isQuoted && (best == nil || candidate.quotedAmountOut > best.quotedAmountOut) {
					best = candidate
				}
			}

			if tt.expectQuoted {
				uassert.True(t, best == selectedPool, "the best quote must be selected")
			}
		})
	}
}

func TestSelectPoolBoundsPoolsWithoutLiquidity(cur realm, t *testing.T) {
	ensureStack(cur)
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	emptyPool := ensureEmptyPool(cur, testBarPath, testFooPath, testFee10000)
	whitelistedPools := newTestWhitelist(append(testStackPoolPaths(), emptyPool)...)

	// A limit 5% below the deep pool's rate: the empty pool is quoted,
	// walks its ticks only up to the limit, and cannot fill the round.
	limit := testPriceLimitFromPool(deepPool, testFooPath, testBarPath, 500)

	for _, quoteAll := range []bool{false, true} {
		selectedPool, candidates := selectPool(whitelistedPools, limit, defaultMaxPoolPriceDeviationRate, defaultMaxPairPriceLimitAge, testFooPath, testBarPath, 10_000, quoteAll)

		uassert.Equal(t, 3, len(candidates))
		uassert.Equal(t, deepPool, selectedPool.poolPath)

		for _, candidate := range candidates {
			if candidate.poolPath != emptyPool {
				continue
			}

			uassert.True(t, strings.Contains(candidate.ineligibleReason, "quote consumed"), candidate.ineligibleReason)
			uassert.False(t, candidate.isQuoted, "a pool that cannot fill the round has no quote")
		}
	}

	// A lone pool is used directly, within the limit: its swap would revert
	// the round, and no quote is spent on it.
	selectedPool, candidates := selectPool(newTestWhitelist(emptyPool), limit, defaultMaxPoolPriceDeviationRate, defaultMaxPairPriceLimitAge, testFooPath, testBarPath, 10_000, false)
	uassert.Equal(t, 1, len(candidates))
	uassert.Equal(t, emptyPool, selectedPool.poolPath)
	uassert.True(t, selectedPool.sqrtPriceLimitX96 != "", "the lone pool carries its swap price limit")

	// Quoted, the lone pool is ineligible.
	selectedPool, candidates = selectPool(newTestWhitelist(emptyPool), limit, defaultMaxPoolPriceDeviationRate, defaultMaxPairPriceLimitAge, testFooPath, testBarPath, 10_000, true)
	uassert.True(t, selectedPool == nil, "a pool that cannot fill the round within the limit cannot be selected")
	uassert.True(t, strings.Contains(candidates[0].ineligibleReason, "quote consumed"), candidates[0].ineligibleReason)
	// An empty pool reports a partial fill of nothing: no smaller round fills.
	uassert.Equal(t, codePartialFill, candidates[0].ineligibleCode)
	uassert.Equal(t, int64(0), candidates[0].partialAmountOut)
	uassert.False(t, hasPartialFill(candidates), "a pool that swaps nothing is not a capacity limit")
}

func TestSelectPoolQuotesLiquidityOutsideTheCurrentPrice(cur realm, t *testing.T) {
	ensureStack(cur)
	// No liquidity at the current tick, some a few ticks above:
	// selling token1 moves the price up into it.
	outOfRangePool := ensureOutOfRangePool(cur, testBarPath, testBazPath, testFee3000, 60, 1200, "10000000")

	liquidity, err := pool.GetLiquidity(outOfRangePool)
	uassert.NoError(t, err)
	uassert.Equal(t, "0", liquidity)

	// A limit 15% below the pool rate lets the swap reach the position.
	limit := testPriceLimitFromPool(outOfRangePool, testBazPath, testBarPath, 1500)

	selectedPool, candidates := selectPool(newTestWhitelist(outOfRangePool), limit, defaultMaxPoolPriceDeviationRate, defaultMaxPairPriceLimitAge, testBazPath, testBarPath, 10_000, true)
	uassert.Equal(t, 1, len(candidates))
	uassert.True(t, selectedPool != nil, candidates[0].ineligibleReason)
	uassert.True(t, selectedPool.quotedAmountOut > 0, "the pool fills from liquidity above the current price")

	// A limit just past the pool fee stops the swap before the position:
	// the pool cannot fill.
	tightLimit := testPriceLimitFromPool(outOfRangePool, testBazPath, testBarPath, 40)
	selectedPool, candidates = selectPool(newTestWhitelist(outOfRangePool), tightLimit, defaultMaxPoolPriceDeviationRate, defaultMaxPairPriceLimitAge, testBazPath, testBarPath, 10_000, true)
	uassert.True(t, selectedPool == nil, "the position is past the tight limit")
	uassert.True(t, strings.Contains(candidates[0].ineligibleReason, "quote consumed"), candidates[0].ineligibleReason)
}

func TestSelectPoolPriceLimitEligibility(cur realm, t *testing.T) {
	ensureStack(cur)
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")

	tests := []struct {
		name           string
		inputToken     string
		outputToken    string
		limit          *pdca.PairPriceLimit
		expectedReason string
		expectedCode   string
	}{
		{name: "no limit", inputToken: testFooPath, outputToken: testBarPath, limit: nil, expectedReason: reasonNoPriceLimit, expectedCode: codeNoPriceLimit},
		{name: "selling token1 above the pool rate", inputToken: testFooPath, outputToken: testBarPath, limit: testPriceLimitFromPool(deepPool, testFooPath, testBarPath, -100), expectedReason: reasonPricePastLimit, expectedCode: codePricePastLimit},
		{name: "selling token0 above the pool rate", inputToken: testBarPath, outputToken: testFooPath, limit: testPriceLimitFromPool(deepPool, testBarPath, testFooPath, -100), expectedReason: reasonPricePastLimit, expectedCode: codePricePastLimit},
		{name: "selling token1 within the limit", inputToken: testFooPath, outputToken: testBarPath, limit: testPriceLimitFromPool(deepPool, testFooPath, testBarPath, 500)},
		{name: "selling token0 within the limit", inputToken: testBarPath, outputToken: testFooPath, limit: testPriceLimitFromPool(deepPool, testBarPath, testFooPath, 500)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			selectedPool, candidates := selectPool(newTestWhitelist(deepPool), tt.limit, defaultMaxPoolPriceDeviationRate, defaultMaxPairPriceLimitAge, tt.inputToken, tt.outputToken, 1_000, true)
			uassert.Equal(t, 1, len(candidates))

			if tt.expectedReason != "" {
				uassert.True(t, selectedPool == nil, "no pool must be selected")
				uassert.Equal(t, tt.expectedReason, candidates[0].ineligibleReason)
				uassert.Equal(t, tt.expectedCode, candidates[0].ineligibleCode)
				uassert.False(t, candidates[0].isQuoted, "an ineligible pool is not quoted")

				return
			}

			uassert.True(t, selectedPool != nil, candidates[0].ineligibleReason)

			// Every unit filled at or above the limit.
			limitAmountOut := u256.MulDiv(u256.NewUint(1_000), tt.limit.MinOutputPerInputX128(), u256.One().Lsh(u256.One(), 128))
			uassert.True(t, u256.NewUint(uint64(selectedPool.quotedAmountOut)).Gte(limitAmountOut), "the quote must reach the limit")
		})
	}
}

func TestSelectPoolExcludesDisplacedPools(cur realm, t *testing.T) {
	ensureStack(cur)
	healthyPool := ensurePool(cur, testBarPath, testBazPath, testFee500, "1000000")
	// Empty pools far on the favorable side of a limit near the healthy price:
	// quoting them would walk hundreds of thousands of ticks.
	highPool := ensureEmptyPoolAtTick(cur, testBarPath, testBazPath, 100, 800_000)
	lowPool := ensureEmptyPoolAtTick(cur, testBarPath, testBazPath, testFee10000, -800_000)
	whitelistedPools := newTestWhitelist(healthyPool, highPool, lowPool)

	tests := []struct {
		name          string
		inputToken    string
		outputToken   string
		displacedPool string
	}{
		// Selling BAR (token0) lowers the price: the pool priced far above is displaced.
		{name: "selling token0", inputToken: testBarPath, outputToken: testBazPath, displacedPool: highPool},
		// Selling BAZ (token1) raises the price: the pool priced far below is displaced.
		{name: "selling token1", inputToken: testBazPath, outputToken: testBarPath, displacedPool: lowPool},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			limit := testPriceLimitFromPool(healthyPool, tt.inputToken, tt.outputToken, 500)

			selectedPool, candidates := selectPool(whitelistedPools, limit, defaultMaxPoolPriceDeviationRate, defaultMaxPairPriceLimitAge, tt.inputToken, tt.outputToken, 1_000, true)
			uassert.Equal(t, 3, len(candidates))
			uassert.True(t, selectedPool != nil, "the healthy pool fills the round")
			uassert.Equal(t, healthyPool, selectedPool.poolPath)

			for _, candidate := range candidates {
				if candidate.poolPath != tt.displacedPool {
					continue
				}

				uassert.Equal(t, codePriceDisplaced, candidate.ineligibleCode)
				uassert.Equal(t, reasonPriceDisplaced, candidate.ineligibleReason)
				uassert.False(t, candidate.isQuoted, "a displaced pool is not quoted")
			}
		})
	}
}

func TestIsDisplacedPool(t *testing.T) {
	q96 := u256.Zero().Lsh(u256.One(), 96)

	// sqrtX96 returns sqrt(numerator/denominator) * 2^96.
	sqrtX96 := func(numerator uint64, denominator uint64) *u256.Uint {
		ratioX192 := u256.MulDiv(u256.NewUint(numerator), u256.Zero().Lsh(u256.One(), 192), u256.NewUint(denominator))
		return sqrtUint256(ratioX192)
	}

	tests := []struct {
		name       string
		current    *u256.Uint
		zeroForOne bool
		rate       int64
		expected   bool
	}{
		{name: "selling token0 within the rate", current: sqrtX96(119, 100), zeroForOne: true, rate: 2_000, expected: false},
		{name: "selling token0 past the rate", current: sqrtX96(121, 100), zeroForOne: true, rate: 2_000, expected: true},
		{name: "selling token1 within the rate", current: sqrtX96(100, 119), zeroForOne: false, rate: 2_000, expected: false},
		{name: "selling token1 past the rate", current: sqrtX96(100, 121), zeroForOne: false, rate: 2_000, expected: true},
		{name: "zero disables the check", current: sqrtX96(1_000_000, 1), zeroForOne: true, rate: 0, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			displaced, err := isDisplacedPool(tt.current, q96, tt.zeroForOne, tt.rate)
			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, displaced)
		})
	}

	_, err := isDisplacedPool(q96, q96, true, pdca.BasisPointDenominator+1)
	uassert.ErrorContains(t, err, errInvalidConfig)
}

func TestSelectRoundPool(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")

	tests := []struct {
		name          string
		outputToken   string
		amountIn      int64
		expectedPool  string
		expectedError []string
	}{
		{name: "fillable round", outputToken: testBarPath, amountIn: 10_000, expectedPool: deepPool},
		{name: "every pool fails", outputToken: testBarPath, amountIn: 10_000_000_000_000, expectedError: []string{errNoEligiblePool, shallowPool, deepPool, "quote consumed"}},
		{name: "no pool", outputToken: testBazPath, amountIn: 1000, expectedError: []string{errNoEligiblePool, "groupId("}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			groupID := pdca.MakeGroupID(testFooPath, tt.outputToken, intervalMinute, 0)
			group := pdca.NewGroup(groupID, testFooPath, tt.outputToken, intervalMinute, 0, 1_000)

			selectedPool, err := selectRoundPool(newTestWhitelist(testStackPoolPaths()...), testLoosePriceLimit(), 0, defaultMaxPairPriceLimitAge, group, tt.amountIn)
			if len(tt.expectedError) > 0 {
				for _, part := range tt.expectedError {
					uassert.ErrorContains(t, err, part)
				}

				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedPool, selectedPool.poolPath)
		})
	}
}

func TestQuoteExactIn(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		inputToken    string
		outputToken   string
		fee           uint32
		amountIn      int64
		expectedError string
		expectedCode  string
	}{
		{name: "selling token1 for token0", inputToken: testFooPath, outputToken: testBarPath, fee: testFee3000, amountIn: 10_000},
		{name: "selling token0 for token1", inputToken: testBarPath, outputToken: testFooPath, fee: testFee3000, amountIn: 10_000},
		{name: "input above the liquidity", inputToken: testFooPath, outputToken: testBarPath, fee: testFee500, amountIn: 10_000_000_000_000, expectedError: "quote consumed", expectedCode: codePartialFill},
		{name: "dust input", inputToken: testFooPath, outputToken: testBarPath, fee: testFee3000, amountIn: 1, expectedError: "no output", expectedCode: codeNoOutput},
		{name: "missing fee tier", inputToken: testFooPath, outputToken: testBarPath, fee: 100, amountIn: 10_000, expectedError: "pool", expectedCode: codeQuoteFailed},
		{name: "missing pair", inputToken: testFooPath, outputToken: testBazPath, fee: testFee500, amountIn: 10_000, expectedError: "pool", expectedCode: codeQuoteFailed},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			zeroForOne, _, _ := swapDirection(tt.inputToken, tt.outputToken)

			amountOut, code, err := quoteExactIn(tt.inputToken, tt.outputToken, tt.fee, testLooseSqrtPriceLimit(zeroForOne), tt.amountIn)
			uassert.Equal(t, tt.expectedCode, code)

			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)

				if tt.expectedCode == codePartialFill {
					// The output of the input the pool could sell.
					uassert.True(t, amountOut > 0, "a partial fill reports its output")
				} else {
					uassert.Equal(t, int64(0), amountOut)
				}

				return
			}

			uassert.NoError(t, err)
			// Earlier tests move the pool price, so only the sign is fixed.
			uassert.True(t, amountOut > 0, "the swap buys output")
		})
	}
}

func TestQuoteReferenceAmountOut(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")

	const amountIn = int64(10_000)

	// The best one-off output: the deep pool's quote.
	deepAmountOut, _, err := quoteExactIn(testFooPath, testBarPath, testFee3000, testLooseSqrtPriceLimit(false), amountIn)
	uassert.NoError(t, err)

	shallowAmountOut, _, err := quoteExactIn(testFooPath, testBarPath, testFee500, testLooseSqrtPriceLimit(false), amountIn)
	uassert.NoError(t, err)

	bestAmountOut := deepAmountOut
	if shallowAmountOut > bestAmountOut {
		bestAmountOut = shallowAmountOut
	}

	tests := []struct {
		name        string
		whitelisted []string
		outputToken string
		amountIn    int64
		expected    int64
	}{
		{name: "best whitelisted pool", whitelisted: []string{shallowPool, deepPool}, outputToken: testBarPath, amountIn: amountIn, expected: bestAmountOut},
		{name: "a single pool is still quoted", whitelisted: []string{deepPool}, outputToken: testBarPath, amountIn: amountIn, expected: deepAmountOut},
		{name: "no whitelisted pool", outputToken: testBarPath, amountIn: amountIn, expected: 0},
		{name: "no pool of the pair", whitelisted: []string{shallowPool, deepPool}, outputToken: testBazPath, amountIn: amountIn, expected: 0},
		{name: "no pool absorbs the whole amount", whitelisted: []string{shallowPool, deepPool}, outputToken: testBarPath, amountIn: 10_000_000_000_000, expected: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			actual := quoteReferenceAmountOut(newTestWhitelist(tt.whitelisted...), testLoosePriceLimit(), 0, defaultMaxPairPriceLimitAge, testFooPath, tt.outputToken, tt.amountIn)
			uassert.Equal(t, tt.expected, actual)
		})
	}
}
