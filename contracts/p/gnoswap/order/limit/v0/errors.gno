package limit

import (
	"errors"
)

// Domain errors carry stable codes shared with the realm's own error codes.
var (
	// ErrInvalidAmountIn is returned when amountIn is not in (0, MaxInt64].
	ErrInvalidAmountIn = errors.New("[GNOSWAP-ORDER-LIMIT-005] invalid amount in (must be > 0)")

	// ErrInvalidMinAmountOut is returned when minAmountOut is not in (0, MaxInt64].
	ErrInvalidMinAmountOut = errors.New("[GNOSWAP-ORDER-LIMIT-006] invalid min amount out (must be > 0)")

	// ErrInvalidSlippage is returned when slippageBps is not in [0, MaxSlippageBps].
	ErrInvalidSlippage = errors.New("[GNOSWAP-ORDER-LIMIT-007] invalid slippage (max 10%)")

	// ErrOrderNotActive is returned when filling an order that is not ACTIVE.
	ErrOrderNotActive = errors.New("[GNOSWAP-ORDER-LIMIT-013] order is not active")

	// ErrOrderExpired is returned when filling an order at or after its deadline.
	ErrOrderExpired = errors.New("[GNOSWAP-ORDER-LIMIT-014] order has expired")

	// ErrInsufficientOutput is returned when a fill reports no output.
	ErrInsufficientOutput = errors.New("[GNOSWAP-ORDER-LIMIT-015] insufficient output amount")

	// ErrInvalidFillAmount is returned when a fill input is not in (0, remaining input].
	ErrInvalidFillAmount = errors.New("[GNOSWAP-ORDER-LIMIT-016] invalid fill amount")

	// ErrAmountOverflow is returned when an amount, including cumulative
	// gross output, would exceed MaxInt64.
	ErrAmountOverflow = errors.New("[GNOSWAP-ORDER-LIMIT-017] amount exceeds int64")

	// ErrSlippageExceeded is returned when a fill's owner-net output is below
	// the order's proportional minimum.
	ErrSlippageExceeded = errors.New("[GNOSWAP-ORDER-LIMIT-018] slippage exceeded, output less than minimum")

	// ErrInvalidFeeBps is returned when an execution fee is not in [0, BpsDenominator).
	ErrInvalidFeeBps = errors.New("[GNOSWAP-ORDER-LIMIT-025] invalid execution fee bps")
)
