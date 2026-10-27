package impl

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
)

// assertIsAdminCall runs the checks shared by admin entry points
// and returns the calling realm.
func (d *dcaOrderImpl) assertIsAdminCall(_ int, rlm realm) realm {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	d.assertIsNotExecuting()

	prev := rlm.Previous()
	access.AssertIsAdminOrGovernance(prev.Address())

	return prev
}

// assertIsNotExecuting rejects re-entry from the swap
// into any state-changing entry point.
func (d *dcaOrderImpl) assertIsNotExecuting() {
	if d.store.IsExecuting() {
		panic(makeErrorWithDetails(errReentrant, "group execution in progress").Error())
	}
}

// assertIsNotHalted rejects the call while any of operations is halted
// for DCA orders in gno.land/r/gnoswap/order/halt.
func assertIsNotHalted(operations ...string) {
	for _, operation := range operations {
		if halt.IsHalted(halt.TargetDCA, operation) {
			panic(makeErrorWithDetails(errHalted, ufmt.Sprintf("operation(%s)", operation)).Error())
		}
	}
}

// assertIsAuthorizedKeeper rejects callers that gno.land/r/gnoswap/order/keeper
// does not allow to run rounds on target, the DCA proxy package path.
// Rounds are public until admin or governance restricts ExecuteGroup
// to a keeper role.
func assertIsAuthorizedKeeper(target string, caller address) {
	if !keeper.IsAuthorized(target, keeper.SelectorExecuteGroup, caller) {
		panic(makeErrorWithDetails(errNotKeeper, ufmt.Sprintf("caller(%s)", caller.String())).Error())
	}
}

// assertIsValidPair checks that inputToken and outputToken differ
// and that at least one direct pool connects them.
func assertIsValidPair(inputToken string, outputToken string) {
	if inputToken == outputToken {
		panic(makeErrorWithDetails(errInvalidToken, ufmt.Sprintf("inputToken and outputToken are both %s", inputToken)).Error())
	}

	if len(getCandidatePools(inputToken, outputToken)) == 0 {
		panic(makeErrorWithDetails(errInvalidPool, ufmt.Sprintf("no pool for %s -> %s", inputToken, outputToken)).Error())
	}
}

// assertIsAllowedInterval checks that new orders may use interval.
func assertIsAllowedInterval(config *pdca.Config, interval int64) {
	if !config.IsAllowedInterval(interval) {
		panic(makeErrorWithDetails(errInvalidInterval, ufmt.Sprintf("interval(%d)", interval)).Error())
	}
}

// assertIsValidOrderSize checks the order against the configured limits.
func assertIsValidOrderSize(config *pdca.Config, amountPerExecution int64, executionCount int64) {
	if amountPerExecution < config.MinAmountPerExecution() {
		panic(makeErrorWithDetails(
			errInvalidAmount,
			ufmt.Sprintf("amountPerExecution(%d) must be >= %d", amountPerExecution, config.MinAmountPerExecution()),
		).Error())
	}

	if executionCount <= 0 || executionCount > config.MaxExecutionCount() {
		panic(makeErrorWithDetails(
			errInvalidExecutionCount,
			ufmt.Sprintf("executionCount(%d) must be in [1, %d]", executionCount, config.MaxExecutionCount()),
		).Error())
	}
}

// assertIsOrderOwner checks that caller owns the order.
func assertIsOrderOwner(order *pdca.Order, caller address) {
	if order.Owner() != caller {
		panic(makeErrorWithDetails(errNotOrderOwner, ufmt.Sprintf("orderId(%d)", order.ID())).Error())
	}
}

// assertIsActiveOrder checks that the order is still active.
func assertIsActiveOrder(order *pdca.Order) {
	if !order.IsActive() {
		panic(makeErrorWithDetails(errOrderNotActive, ufmt.Sprintf("orderId(%d) status(%s)", order.ID(), order.Status())).Error())
	}
}

// assertIsValidProtocolFeeRate checks that the rate is within [0, 10000] basis points.
func assertIsValidProtocolFeeRate(protocolFeeRate int64) {
	if protocolFeeRate < 0 || protocolFeeRate > pdca.MaxProtocolFeeRate {
		panic(makeErrorWithDetails(
			errInvalidProtocolFeeRate,
			ufmt.Sprintf("protocolFeeRate(%d) must be in [0, %d]", protocolFeeRate, pdca.MaxProtocolFeeRate),
		).Error())
	}
}
