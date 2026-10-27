package impl

import (
	"chain"
	"gno.land/p/gnoswap/utils/v1"
)

// SetExecutionFeeBps changes the rate snapshotted by future orders only.
func (l *limitOrderImpl) SetExecutionFeeBps(_ int, rlm realm, feeBps int64) {
	prev := l.assertIsAdminCall(0, rlm)
	if feeBps < 0 || feeBps > maxExecutionFeeBps {
		panic(makeErrorWithDetails(errInvalidConfig, "executionFeeBps must be in [0, 50]").Error())
	}
	config := l.store.GetConfig()
	old := config.ExecutionFeeBps()
	config.SetExecutionFeeBps(feeBps)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "executionFeeBps", old, feeBps)
}

// SetOrderDeadlines keeps new orders within the five-minute/30-day envelope.
func (l *limitOrderImpl) SetOrderDeadlines(_ int, rlm realm, minDuration, maxDuration int64) {
	prev := l.assertIsAdminCall(0, rlm)
	if minDuration < minOrderDuration || maxDuration > maxOrderDuration || minDuration > maxDuration {
		panic(makeErrorWithDetails(errInvalidConfig, "invalid order duration range").Error())
	}
	config := l.store.GetConfig()
	oldMin, oldMax := config.MinOrderDuration(), config.MaxOrderDuration()
	config.SetMinOrderDuration(minDuration)
	config.SetMaxOrderDuration(maxDuration)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "minOrderDuration", oldMin, minDuration)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxOrderDuration", oldMax, maxDuration)
}

// SetMaxCleanupBatch bounds examined records, not just successful refunds.
func (l *limitOrderImpl) SetMaxCleanupBatch(_ int, rlm realm, maxOrders int64) {
	prev := l.assertIsAdminCall(0, rlm)
	if maxOrders < 1 || maxOrders > maxCleanupBatch {
		panic(makeErrorWithDetails(errInvalidConfig, "maxCleanupBatch must be in [1, "+utils.FormatInt(maxCleanupBatch)+"]").Error())
	}
	config := l.store.GetConfig()
	old := config.MaxCleanupBatch()
	config.SetMaxCleanupBatch(maxOrders)
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxCleanupBatch", old, maxOrders)
}

// SetFeeRecipient changes the global recipient used for fee transfers
// immediately.
func (l *limitOrderImpl) SetFeeRecipient(_ int, rlm realm, recipient address) {
	prev := l.assertIsAdminCall(0, rlm)
	if !recipient.IsValid() {
		panic(makeErrorWithDetails(errInvalidConfig, "feeRecipient must be a valid address").Error())
	}

	config := l.store.GetConfig()
	old := config.FeeRecipient()
	config.SetFeeRecipient(recipient)
	chain.Emit(
		"LimitOrderConfigUpdated",
		"prevAddr", prev.Address().String(),
		"prevRealm", prev.PkgPath(),
		"key", "feeRecipient",
		"prevValue", old.String(),
		"newValue", recipient.String(),
	)
}
