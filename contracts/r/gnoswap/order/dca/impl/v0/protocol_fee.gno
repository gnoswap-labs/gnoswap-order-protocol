package impl

import (
	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"
	bptree "gno.land/p/nt/bptree/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/halt/v1"

	pf "gno.land/r/gnoswap/protocol_fee"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
)

// SetProtocolFeeRate sets the protocol fee rate, in basis points,
// applied to the output of later executions.
// Admin or governance only.
func (d *dcaOrderImpl) SetProtocolFeeRate(_ int, rlm realm, protocolFeeRate int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	d.assertIsNotExecuting()

	prev := rlm.Previous()
	access.AssertIsAdminOrGovernance(prev.Address())
	assertIsValidProtocolFeeRate(protocolFeeRate)

	config := d.store.GetConfig()
	previousProtocolFeeRate := config.ProtocolFeeRate()

	if err := config.SetProtocolFeeRate(protocolFeeRate); err != nil {
		panic(makeErrorWithDetails(errInvalidProtocolFeeRate, err.Error()).Error())
	}

	emitProtocolFeeRateChanged(prev.Address(), prev.PkgPath(), previousProtocolFeeRate, protocolFeeRate)
}

// collectProtocolFee forwards protocolFeeAmount, plus anything already
// pending for tokenPath, to the protocol fee realm.
// When collection is halted or the protocol fee realm rejects it,
// the total is held as pending and forwarded by a later execution
// that collects the same token, so a halt never blocks execution.
// It returns the amount forwarded and the amount left pending.
func (d *dcaOrderImpl) collectProtocolFee(_ int, rlm realm, tokenPath string, protocolFeeAmount int64) (int64, int64) {
	pendingProtocolFees := d.store.GetPendingProtocolFees()

	pendingAmount := getPendingProtocolFeeAmount(pendingProtocolFees, tokenPath)

	totalAmount := gnsmath.SafeAddInt64(pendingAmount, protocolFeeAmount)
	if totalAmount <= 0 {
		return 0, 0
	}

	if halt.IsHaltedProtocolFee() {
		pendingProtocolFees.Set(tokenPath, totalAmount)
		return 0, totalAmount
	}

	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, totalAmount)

	// AddToProtocolFee pulls the approved amount from this realm.
	// On error nothing was pulled: withdraw the approval and keep it pending.
	if err := pf.AddToProtocolFee(cross(rlm), tokenPath, totalAmount); err != nil {
		common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, 0)
		pendingProtocolFees.Set(tokenPath, totalAmount)

		return 0, totalAmount
	}

	if pendingAmount > 0 {
		pendingProtocolFees.Remove(tokenPath)
	}

	return totalAmount, 0
}

// getPendingProtocolFeeAmount returns the protocol fee of tokenPath
// held by this realm, 0 if none.
func getPendingProtocolFeeAmount(pendingProtocolFees *bptree.BPTree, tokenPath string) int64 {
	value := pendingProtocolFees.Get(tokenPath)
	if value == nil {
		return 0
	}

	return value.(int64)
}
