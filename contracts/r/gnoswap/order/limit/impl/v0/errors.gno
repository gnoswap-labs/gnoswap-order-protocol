package impl

import (
	plimit "gno.land/p/gnoswap/order/limit/v0"
	ufmt "gno.land/p/nt/ufmt/v0"
)

const (
	errInvalidTokenIn      = "[GNOSWAP-ORDER-LIMIT-002] invalid token in"
	errInvalidTokenOut     = "[GNOSWAP-ORDER-LIMIT-003] invalid token out"
	errSameToken           = "[GNOSWAP-ORDER-LIMIT-004] token in and token out must be different"
	errInvalidAmountIn     = "[GNOSWAP-ORDER-LIMIT-005] invalid amount in (must be > 0)"
	errInvalidMinAmountOut = "[GNOSWAP-ORDER-LIMIT-006] invalid min amount out (must be > 0)"
	errInvalidSlippage     = "[GNOSWAP-ORDER-LIMIT-007] invalid slippage (max 10%)"
	errPoolNotFound        = "[GNOSWAP-ORDER-LIMIT-009] pool not found"
	errDeadlineTooShort    = "[GNOSWAP-ORDER-LIMIT-010] deadline too short"
	errDeadlineTooLong     = "[GNOSWAP-ORDER-LIMIT-011] deadline too long"
	errOrderNotFound       = "[GNOSWAP-ORDER-LIMIT-012] order not found"
	errOrderNotActive      = "[GNOSWAP-ORDER-LIMIT-013] order is not active"
	errOrderExpired        = "[GNOSWAP-ORDER-LIMIT-014] order has expired"
	errInsufficientOutput  = "[GNOSWAP-ORDER-LIMIT-015] insufficient output amount"
	errInvalidFillAmount   = "[GNOSWAP-ORDER-LIMIT-016] invalid fill amount"
	errAmountOverflow      = "[GNOSWAP-ORDER-LIMIT-017] amount exceeds int64"
	errSlippageExceeded    = "[GNOSWAP-ORDER-LIMIT-018] slippage exceeded, output less than minimum"
	errNotOrderOwner       = "[GNOSWAP-ORDER-LIMIT-019] unauthorized caller"
	errAlreadyExecuted     = "[GNOSWAP-ORDER-LIMIT-020] already executed"
	errAlreadyCancelled    = "[GNOSWAP-ORDER-LIMIT-021] already cancelled"
	errReentrant           = "[GNOSWAP-ORDER-LIMIT-022] reentrant call"
	errInvalidConfig       = "[GNOSWAP-ORDER-LIMIT-023] invalid config"
	errInvalidState        = "[GNOSWAP-ORDER-LIMIT-024] invalid accounting state"
	errInvalidFeeBps       = "[GNOSWAP-ORDER-LIMIT-025] invalid execution fee bps"
	errNoExecutablePool    = "[GNOSWAP-ORDER-LIMIT-032] no executable direct pool"
)

func makeErrorWithDetails(message string, details string) error {
	return ufmt.Errorf("%s || %s", message, details)
}

// Pure-package errors have no realm codes. Translate them at the public boundary.
func realmError(err error) error {
	message := ""
	switch err {
	case plimit.ErrInvalidAmountIn:
		message = errInvalidAmountIn
	case plimit.ErrInvalidMinAmountOut:
		message = errInvalidMinAmountOut
	case plimit.ErrInvalidSlippage:
		message = errInvalidSlippage
	case plimit.ErrOrderNotActive:
		message = errOrderNotActive
	case plimit.ErrOrderExpired:
		message = errOrderExpired
	case plimit.ErrInsufficientOutput:
		message = errInsufficientOutput
	case plimit.ErrInvalidFillAmount:
		message = errInvalidFillAmount
	case plimit.ErrAmountOverflow:
		message = errAmountOverflow
	case plimit.ErrSlippageExceeded:
		message = errSlippageExceeded
	case plimit.ErrInvalidFeeBps:
		message = errInvalidFeeBps
	default:
		return err
	}
	return makeErrorWithDetails(message, err.Error())
}
