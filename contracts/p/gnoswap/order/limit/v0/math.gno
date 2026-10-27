package limit

import (
	"math"

	u256 "gno.land/p/gnoswap/uint256/v1"
)

// Read-only constants: never pass them to a mutating u256 method.
var (
	maxInt64U256 = u256.NewUint(uint64(math.MaxInt64))
)

// Every product below has int64 or bps operands, so it fits in 140 bits and
// never relies on truncating uint256 overflow.

// CumulativeExecutionFee returns floor(grossOutput * feeBps / BpsDenominator):
// the total execution fee owed on an order's cumulative Router-net output.
// The fee of one fill is the increase of this value, so splitting a fill
// never lowers the total fee.
func CumulativeExecutionFee(grossOutput int64, feeBps int64) (int64, error) {
	if grossOutput < 0 {
		return 0, ErrInsufficientOutput
	}
	if !isValidFeeBps(feeBps) {
		return 0, ErrInvalidFeeBps
	}

	return toInt64(u256.MulDiv(
		u256.NewUint(uint64(grossOutput)),
		u256.NewUint(uint64(feeBps)),
		u256.NewUint(uint64(BpsDenominator)),
	))
}

// proportionalMinimumOutput returns
// ceil(minAmountOut * fillInput * (BpsDenominator-slippageBps) / (amountIn * BpsDenominator)):
// the owner-net output a fill of fillInput must deliver, rounded up so the
// order's slippage-adjusted ratio is never undercut.
// Callers validate amountIn > 0, minAmountOut > 0, 0 <= fillInput <= amountIn
// and 0 <= slippageBps <= MaxSlippageBps.
func proportionalMinimumOutput(amountIn, minAmountOut, slippageBps, fillInput int64) (int64, error) {
	numerator := u256.Zero().Mul(u256.NewUint(uint64(minAmountOut)), u256.NewUint(uint64(fillInput)))
	numerator.Mul(numerator, u256.NewUint(uint64(BpsDenominator-slippageBps)))
	denominator := u256.Zero().Mul(u256.NewUint(uint64(amountIn)), u256.NewUint(uint64(BpsDenominator)))

	return toInt64(u256.DivRoundingUp(numerator, denominator))
}

// requiredGrossOutput returns the least cumulative gross output whose
// owner-net share reaches requiredNet. With
// net(G) = G-floor(G*f/D) = ceil(G*(D-f)/D),
// it is floor((requiredNet-1)*D/(D-f))+1.
// requiredNet must be positive and feeBps valid. The result may exceed
// MaxInt64, in which case it returns ErrAmountOverflow.
func requiredGrossOutput(requiredNet *u256.Uint, feeBps int64) (int64, error) {
	numerator := u256.Zero().Sub(requiredNet, u256.One())
	required := u256.MulDiv(
		numerator,
		u256.NewUint(uint64(BpsDenominator)),
		u256.NewUint(uint64(BpsDenominator-feeBps)),
	)
	required.Add(required, u256.One())

	return toInt64(required)
}

func isValidFeeBps(feeBps int64) bool {
	return feeBps >= 0 && feeBps < BpsDenominator
}

// toInt64 converts a non-negative u256 to int64, or returns ErrAmountOverflow.
func toInt64(v *u256.Uint) (int64, error) {
	if v.Gt(maxInt64U256) {
		return 0, ErrAmountOverflow
	}

	return int64(v.Uint64()), nil
}
