package impl

import (
	"strings"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	uassert "gno.land/p/nt/uassert/v0"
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
			selectedPool, candidates := selectPool(newTestWhitelist(testStackPoolPaths()...), tt.inputToken, tt.outputToken, tt.amountIn, tt.quoteAll)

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

func TestSelectPoolSkipsPoolsWithoutLiquidity(cur realm, t *testing.T) {
	ensureStack(cur)
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	emptyPool := ensureEmptyPool(cur, testBarPath, testFooPath, testFee10000)
	whitelistedPools := newTestWhitelist(append(testStackPoolPaths(), emptyPool)...)

	for _, quoteAll := range []bool{false, true} {
		selectedPool, candidates := selectPool(whitelistedPools, testFooPath, testBarPath, 10_000, quoteAll)

		uassert.Equal(t, 3, len(candidates))
		uassert.Equal(t, deepPool, selectedPool.poolPath)

		for _, candidate := range candidates {
			if candidate.poolPath != emptyPool {
				continue
			}

			uassert.Equal(t, reasonNoActiveLiquidity, candidate.ineligibleReason)
			uassert.False(t, candidate.isQuoted, "a pool without liquidity is not quoted")
		}
	}

	// A lone pool without liquidity is still used directly: its swap
	// reverts the round, and no quote is spent on it.
	selectedPool, candidates := selectPool(newTestWhitelist(emptyPool), testFooPath, testBarPath, 10_000, false)
	uassert.Equal(t, 1, len(candidates))
	uassert.Equal(t, emptyPool, selectedPool.poolPath)

	// Quoted, the lone pool is ineligible.
	selectedPool, candidates = selectPool(newTestWhitelist(emptyPool), testFooPath, testBarPath, 10_000, true)
	uassert.True(t, selectedPool == nil, "a pool without liquidity cannot be selected from a quote")
	uassert.Equal(t, reasonNoActiveLiquidity, candidates[0].ineligibleReason)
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

			selectedPool, err := selectRoundPool(newTestWhitelist(testStackPoolPaths()...), group, tt.amountIn)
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
	}{
		{name: "selling token1 for token0", inputToken: testFooPath, outputToken: testBarPath, fee: testFee3000, amountIn: 10_000},
		{name: "selling token0 for token1", inputToken: testBarPath, outputToken: testFooPath, fee: testFee3000, amountIn: 10_000},
		{name: "input above the liquidity", inputToken: testFooPath, outputToken: testBarPath, fee: testFee500, amountIn: 10_000_000_000_000, expectedError: "quote consumed"},
		{name: "dust input", inputToken: testFooPath, outputToken: testBarPath, fee: testFee3000, amountIn: 1, expectedError: "no output"},
		{name: "missing fee tier", inputToken: testFooPath, outputToken: testBarPath, fee: 100, amountIn: 10_000, expectedError: "pool"},
		{name: "missing pair", inputToken: testFooPath, outputToken: testBazPath, fee: testFee500, amountIn: 10_000, expectedError: "pool"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			amountOut, err := quoteExactIn(tt.inputToken, tt.outputToken, tt.fee, tt.amountIn)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				uassert.Equal(t, int64(0), amountOut)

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
	deepAmountOut, err := quoteExactIn(testFooPath, testBarPath, testFee3000, amountIn)
	uassert.NoError(t, err)

	shallowAmountOut, err := quoteExactIn(testFooPath, testBarPath, testFee500, amountIn)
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
			actual := quoteReferenceAmountOut(newTestWhitelist(tt.whitelisted...), testFooPath, tt.outputToken, tt.amountIn)
			uassert.Equal(t, tt.expected, actual)
		})
	}
}

func TestQuoteOrderReference(cur realm, t *testing.T) {
	ensureStack(cur)
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	whitelist := newTestWhitelist(deepPool)

	const amountIn = int64(10_000)

	swapAmountOut := quoteReferenceAmountOut(whitelist, testFooPath, testBarPath, amountIn)
	uassert.True(t, swapAmountOut > 0, "the deposit is quoted")

	tests := []struct {
		name                       string
		outputToken                string
		executionFeeRate           int64
		expectedSwapAmountOut      int64
		expectedExecutionFeeAmount int64
		expectedError              string
	}{
		{name: "no execution fee", outputToken: testBarPath, executionFeeRate: 0, expectedSwapAmountOut: swapAmountOut},
		{
			name:                       "default execution fee",
			outputToken:                testBarPath,
			executionFeeRate:           defaultExecutionFeeRate,
			expectedSwapAmountOut:      swapAmountOut,
			expectedExecutionFeeAmount: swapAmountOut * defaultExecutionFeeRate / 10_000,
		},
		{
			name:                       "maximum execution fee",
			outputToken:                testBarPath,
			executionFeeRate:           pdca.MaxExecutionFeeRate,
			expectedSwapAmountOut:      swapAmountOut,
			expectedExecutionFeeAmount: swapAmountOut * pdca.MaxExecutionFeeRate / 10_000,
		},
		{name: "no pool of the pair", outputToken: testBazPath, executionFeeRate: defaultExecutionFeeRate},
		{name: "negative execution fee rate", outputToken: testBarPath, executionFeeRate: -1, expectedError: pdca.ErrInvalidInput.Error()},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			reference, err := quoteOrderReference(whitelist, testFooPath, tt.outputToken, amountIn, tt.executionFeeRate)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedSwapAmountOut, reference.swapAmountOut)
			uassert.Equal(t, tt.expectedExecutionFeeAmount, reference.executionFeeAmount)
			uassert.Equal(t, tt.expectedSwapAmountOut-tt.expectedExecutionFeeAmount, reference.amountOut)
			uassert.Equal(t, tt.executionFeeRate, reference.executionFeeRate)
		})
	}
}
