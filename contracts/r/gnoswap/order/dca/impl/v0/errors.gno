package impl

import (
	ufmt "gno.land/p/nt/ufmt/v0"
)

const (
	errInvalidPool             = "[GNOSWAP-ORDER-DCA-001] invalid pool"
	errInvalidToken            = "[GNOSWAP-ORDER-DCA-002] invalid token"
	errInvalidInterval         = "[GNOSWAP-ORDER-DCA-003] invalid interval"
	errInvalidAmount           = "[GNOSWAP-ORDER-DCA-004] invalid amount"
	errInvalidExecutionCount   = "[GNOSWAP-ORDER-DCA-005] invalid number of executions"
	errOrderNotFound           = "[GNOSWAP-ORDER-DCA-006] order not found"
	errOrderNotActive          = "[GNOSWAP-ORDER-DCA-007] order is not active"
	errNotOrderOwner           = "[GNOSWAP-ORDER-DCA-008] caller is not the order owner"
	errGroupNotFound           = "[GNOSWAP-ORDER-DCA-009] group not found"
	errGroupNotExecutable      = "[GNOSWAP-ORDER-DCA-010] group is not executable"
	errSwapMismatch            = "[GNOSWAP-ORDER-DCA-011] swap result mismatch"
	errInvalidConfig           = "[GNOSWAP-ORDER-DCA-012] invalid config"
	errInvalidAddress          = "[GNOSWAP-ORDER-DCA-013] invalid address"
	errInsufficientCreationFee = "[GNOSWAP-ORDER-DCA-014] insufficient pending creation fee"
	errInvalidState            = "[GNOSWAP-ORDER-DCA-015] invalid accounting state"
	errOverflow                = "[GNOSWAP-ORDER-DCA-016] overflow"
	errReentrant               = "[GNOSWAP-ORDER-DCA-017] reentrant call during group execution"
	errInvalidCursor           = "[GNOSWAP-ORDER-DCA-020] invalid cursor"
	errClaimFirst              = "[GNOSWAP-ORDER-DCA-022] accrued output exceeds a single transfer; claim before cancelling"
	errPriceDeviation          = "[GNOSWAP-ORDER-DCA-023] pool price deviates from its TWAP"
	errOracleUnavailable       = "[GNOSWAP-ORDER-DCA-024] pool oracle history unavailable"
	errNotKeeper               = "[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
	errNoEligiblePool          = "[GNOSWAP-ORDER-DCA-026] no eligible pool"
	errInvalidProtocolFeeRate  = "[GNOSWAP-ORDER-DCA-027] invalid protocol fee rate"
	errHalted                  = "[GNOSWAP-ORDER-DCA-028] operation halted"
)

func makeErrorWithDetails(message string, details string) error {
	return ufmt.Errorf("%s || %s", message, details)
}
