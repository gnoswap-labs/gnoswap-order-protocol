package impl

import (
	"gno.land/p/gnoswap/utils/v1"
)

// SetExecutionFeeBps changes the rate snapshotted by future orders only.
func (l *limitOrderImpl) SetExecutionFeeBps(_ int, rlm realm, executionFeeBps int64) {
	prev := l.assertIsAdminCall(0, rlm)

	if executionFeeBps < 0 || executionFeeBps > maxExecutionFeeBps {
		panic(makeErrorWithDetails(errInvalidConfig, "executionFeeBps must be in [0, 50]").Error())
	}

	config := l.store.GetConfig()
	old := config.ExecutionFeeBps()
	config.SetExecutionFeeBps(executionFeeBps)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "executionFeeBps", utils.FormatInt(old), utils.FormatInt(executionFeeBps))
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

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "minOrderDuration", utils.FormatInt(oldMin), utils.FormatInt(minDuration))
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxOrderDuration", utils.FormatInt(oldMax), utils.FormatInt(maxDuration))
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

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxCleanupBatch", utils.FormatInt(old), utils.FormatInt(maxOrders))
}
