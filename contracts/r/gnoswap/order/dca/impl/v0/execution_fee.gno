package impl

import (
	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	bptree "gno.land/p/nt/bptree/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"

	pf "gno.land/r/gnoswap/protocol_fee"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
)

// SetExecutionFeeRate sets the execution fee rate, in basis points,
// applied to the output of later executions.
// Admin or governance only.
func (d *dcaOrderImpl) SetExecutionFeeRate(_ int, rlm realm, executionFeeRate int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	d.assertIsNotExecuting()

	prev := rlm.Previous()
	access.AssertIsAdminOrGovernance(prev.Address())

	config := d.store.GetConfig()
	previousExecutionFeeRate := config.ExecutionFeeRate()

	if err := config.SetExecutionFeeRate(executionFeeRate); err != nil {
		panic(makeErrorWithDetails(
			errInvalidExecutionFeeRate,
			ufmt.Sprintf("executionFeeRate(%d) must be in [0, %d]", executionFeeRate, pdca.MaxExecutionFeeRate),
		).Error())
	}

	emitExecutionFeeRateChanged(prev.Address(), prev.PkgPath(), previousExecutionFeeRate, executionFeeRate)
}

// collectExecutionFee forwards executionFeeAmount, plus anything already
// pending for tokenPath, to the protocol fee realm.
// When collection is halted or the protocol fee realm rejects it,
// the total is held as pending and forwarded by a later execution
// that collects the same token, so a halt never blocks execution.
// It returns the amount forwarded and the amount left pending.
func (d *dcaOrderImpl) collectExecutionFee(_ int, rlm realm, tokenPath string, executionFeeAmount int64) (int64, int64) {
	pendingExecutionFees := d.store.GetPendingExecutionFees()

	pendingAmount := getPendingExecutionFeeAmount(pendingExecutionFees, tokenPath)

	totalAmount := gnsmath.SafeAddInt64(pendingAmount, executionFeeAmount)
	if totalAmount <= 0 {
		return 0, 0
	}

	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, totalAmount)

	// AddToProtocolFee pulls the approved amount from this realm. It returns
	// an error while its collection is halted; nothing was pulled then:
	// withdraw the approval and keep it pending.
	if err := pf.AddToProtocolFee(cross(rlm), tokenPath, totalAmount); err != nil {
		common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, 0)
		pendingExecutionFees.Set(tokenPath, totalAmount)

		return 0, totalAmount
	}

	if pendingAmount > 0 {
		pendingExecutionFees.Remove(tokenPath)
	}

	return totalAmount, 0
}

// getPendingExecutionFeeAmount returns the execution fee of tokenPath
// held by this realm, 0 if none.
func getPendingExecutionFeeAmount(pendingExecutionFees *bptree.BPTree, tokenPath string) int64 {
	value := pendingExecutionFees.Get(tokenPath)
	if value == nil {
		return 0
	}

	return value.(int64)
}
