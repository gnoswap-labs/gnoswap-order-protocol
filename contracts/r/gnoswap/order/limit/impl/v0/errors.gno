package impl

import ufmt "gno.land/p/nt/ufmt/v0"

const (
	errInvalidTokenIn   = "[GNOSWAP-ORDER-LIMIT-002] invalid token in"
	errInvalidTokenOut  = "[GNOSWAP-ORDER-LIMIT-003] invalid token out"
	errSameToken        = "[GNOSWAP-ORDER-LIMIT-004] token in and token out must be different"
	errPoolNotFound     = "[GNOSWAP-ORDER-LIMIT-009] pool not found"
	errDeadlineTooShort = "[GNOSWAP-ORDER-LIMIT-010] deadline too short"
	errDeadlineTooLong  = "[GNOSWAP-ORDER-LIMIT-011] deadline too long"
	errOrderNotFound    = "[GNOSWAP-ORDER-LIMIT-012] order not found"
	errNotOrderOwner    = "[GNOSWAP-ORDER-LIMIT-019] unauthorized caller"
	errAlreadyExecuted  = "[GNOSWAP-ORDER-LIMIT-020] already executed"
	errAlreadyCancelled = "[GNOSWAP-ORDER-LIMIT-021] already cancelled"
	errReentrant        = "[GNOSWAP-ORDER-LIMIT-022] reentrant call"
	errInvalidConfig    = "[GNOSWAP-ORDER-LIMIT-023] invalid config"
	errInvalidState     = "[GNOSWAP-ORDER-LIMIT-024] invalid accounting state"
	errNoExecutablePool = "[GNOSWAP-ORDER-LIMIT-032] no executable direct pool"
)

func makeErrorWithDetails(message, details string) error {
	return ufmt.Errorf("%s || %s", message, details)
}
