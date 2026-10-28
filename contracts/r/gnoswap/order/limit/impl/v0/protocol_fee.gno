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

// collectProtocolFee follows DCA's policy: keep fees pending while collection
// is halted or rejected, and retry on the next fill with the same output token.
// It also runs for zero-protocol-fee fills so they can forward earlier pending fees.
// It returns the amount forwarded and the amount left pending.
func (l *limitOrderImpl) collectProtocolFee(_ int, rlm realm, tokenPath string, protocolFee int64) (int64, int64) {
	pendingProtocolFees := l.store.GetPendingProtocolFees()
	pendingAmount := getPendingProtocolFeeAmount(pendingProtocolFees, tokenPath)

	totalAmount := gnsmath.SafeAddInt64(pendingAmount, protocolFee)
	if totalAmount <= 0 {
		return 0, 0
	}

	if halt.IsHaltedProtocolFee() {
		pendingProtocolFees.Set(tokenPath, totalAmount)
		return 0, totalAmount
	}

	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, totalAmount)
	err := pf.AddToProtocolFee(cross(rlm), tokenPath, totalAmount)
	common.SafeGRC20Approve(0, rlm, tokenPath, protocolFeeAddress, 0)

	if err != nil {
		pendingProtocolFees.Set(tokenPath, totalAmount)
		return 0, totalAmount
	}

	if pendingAmount > 0 {
		pendingProtocolFees.Remove(tokenPath)
	}

	return totalAmount, 0
}

func getPendingProtocolFeeAmount(pendingProtocolFees *bptree.BPTree, tokenPath string) int64 {
	value := pendingProtocolFees.Get(tokenPath)
	if value == nil {
		return 0
	}

	return value.(int64)
}
