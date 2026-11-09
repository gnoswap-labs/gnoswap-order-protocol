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
	errNotOrderOwner           = "[GNOSWAP-ORDER-DCA-008] caller is not the order owner"
	errGroupNotFound           = "[GNOSWAP-ORDER-DCA-009] group not found"
	errGroupNotExecutable      = "[GNOSWAP-ORDER-DCA-010] group is not executable"
	errSwapMismatch            = "[GNOSWAP-ORDER-DCA-011] swap result mismatch"
	errInvalidConfig           = "[GNOSWAP-ORDER-DCA-012] invalid config"
	errInvalidState            = "[GNOSWAP-ORDER-DCA-015] invalid accounting state"
	errOverflow                = "[GNOSWAP-ORDER-DCA-016] overflow"
	errReentrant               = "[GNOSWAP-ORDER-DCA-017] reentrant call during group execution"
	errInvalidCursor           = "[GNOSWAP-ORDER-DCA-020] invalid cursor"
	errNotKeeper               = "[GNOSWAP-ORDER-DCA-025] caller is not an authorized keeper"
	errNoEligiblePool          = "[GNOSWAP-ORDER-DCA-026] no eligible pool"
	errInvalidExecutionFeeRate = "[GNOSWAP-ORDER-DCA-027] invalid execution fee rate"
	errInvalidSlotOffset       = "[GNOSWAP-ORDER-DCA-028] invalid slot offset"
	errInvalidSlotStep         = "[GNOSWAP-ORDER-DCA-029] invalid slot step"
	errHalted                  = "[GNOSWAP-ORDER-DCA-031] operation halted"
	errAmountInMismatch        = "[GNOSWAP-ORDER-DCA-032] round input does not match the quote"
	errInvalidWhitelistedPool  = "[GNOSWAP-ORDER-DCA-033] invalid whitelisted pool"
	errInsufficientOrderOutput = "[GNOSWAP-ORDER-DCA-034] insufficient output per order"
	errInvalidSwapCallback     = "[GNOSWAP-ORDER-DCA-036] invalid swap callback"
	errInsufficientSwapOutput  = "[GNOSWAP-ORDER-DCA-037] swap output below amountOutMin"
)

func makeErrorWithDetails(message string, details string) error {
	return ufmt.Errorf("%s || %s", message, details)
}
