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

// SetExecutionFeeRate changes the rate snapshotted by future orders only.
// Admin or governance only.
func (l *limitOrderImpl) SetExecutionFeeRate(_ int, rlm realm, executionFeeRate int64) {
	prev := l.assertIsAdminCall(0, rlm)

	config := l.store.GetConfig()

	previousExecutionFeeRate := config.ExecutionFeeRate()
	if err := config.SetExecutionFeeRate(executionFeeRate); err != nil {
		panic(makeErrorWithDetails(errInvalidExecutionFeeRate, err.Error()).Error())
	}

	emitExecutionFeeRateChanged(prev.Address(), prev.PkgPath(), previousExecutionFeeRate, executionFeeRate)
}

// collectExecutionFee follows DCA's policy: keep execution fees pending while collection
// is halted or rejected, and retry on the next fill with the same output token.
// It also runs for zero execution-fee fills so they can forward earlier pending fees.
// It returns the amount forwarded and the amount left pending.
func (l *limitOrderImpl) collectExecutionFee(_ int, rlm realm, tokenPath string, executionFeeAmount int64) (int64, int64) {
	pendingExecutionFees := l.store.GetPendingExecutionFees()
	pendingAmount := getPendingExecutionFeeAmount(pendingExecutionFees, tokenPath)

	totalAmount := gnsmath.SafeAddInt64(pendingAmount, executionFeeAmount)
	if totalAmount <= 0 {
		return 0, 0
	}

	if halt.IsHaltedProtocolFee() {
		pendingExecutionFees.Set(tokenPath, totalAmount)
		return 0, totalAmount
	}

	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, totalAmount)
	err := pf.AddToProtocolFee(cross(rlm), tokenPath, totalAmount)
	common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, 0)

	if err != nil {
		pendingExecutionFees.Set(tokenPath, totalAmount)
		return 0, totalAmount
	}

	if pendingAmount > 0 {
		pendingExecutionFees.Remove(tokenPath)
	}

	return totalAmount, 0
}

func getPendingExecutionFeeAmount(pendingExecutionFees *bptree.BPTree, tokenPath string) int64 {
	value := pendingExecutionFees.Get(tokenPath)
	if value == nil {
		return 0
	}

	return value.(int64)
}
