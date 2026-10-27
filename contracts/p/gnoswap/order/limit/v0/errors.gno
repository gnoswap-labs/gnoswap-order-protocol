package limit

import (
	"errors"
)

var (
	// ErrInvalidAmountIn is returned when amountIn is not in (0, MaxInt64].
	ErrInvalidAmountIn = errors.New("invalid amount in (must be > 0)")

	// ErrInvalidMinAmountOut is returned when minAmountOut is not in (0, MaxInt64].
	ErrInvalidMinAmountOut = errors.New("invalid min amount out (must be > 0)")

	// ErrInvalidSlippage is returned when slippageBps is not in [0, MaxSlippageBps].
	ErrInvalidSlippage = errors.New("invalid slippage (max 10%)")

	// ErrOrderNotActive is returned when filling an order that is not ACTIVE.
	ErrOrderNotActive = errors.New("order is not active")

	// ErrOrderExpired is returned when filling an order at or after its deadline.
	ErrOrderExpired = errors.New("order has expired")

	// ErrInsufficientOutput is returned when a fill reports no output.
	ErrInsufficientOutput = errors.New("insufficient output amount")

	// ErrInvalidFillAmount is returned when a fill input is not in (0, remaining input].
	ErrInvalidFillAmount = errors.New("invalid fill amount")

	// ErrAmountOverflow is returned when an amount, including cumulative
	// gross output, would exceed MaxInt64.
	ErrAmountOverflow = errors.New("amount exceeds int64")

	// ErrSlippageExceeded is returned when a fill's owner-net output is below
	// the order's proportional minimum.
	ErrSlippageExceeded = errors.New("slippage exceeded, output less than minimum")

	// ErrInvalidFeeBps is returned when an execution fee is not in [0, BpsDenominator).
	ErrInvalidFeeBps = errors.New("invalid execution fee bps")
)
