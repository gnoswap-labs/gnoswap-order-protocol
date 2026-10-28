package impl

import (
	"gno.land/p/gnoswap/utils/v1"
)

// SetProtocolFeeRate changes the rate snapshotted by future orders only.
// Admin or governance only.
func (l *limitOrderImpl) SetProtocolFeeRate(_ int, rlm realm, protocolFeeRate int64) {
	prev := l.assertIsAdminCall(0, rlm)

	config := l.store.GetConfig()

	previousProtocolFeeRate := config.ProtocolFeeRate()
	if err := config.SetProtocolFeeRate(protocolFeeRate); err != nil {
		panic(makeErrorWithDetails(errInvalidProtocolFeeRate, err.Error()).Error())
	}

	emitProtocolFeeRateChanged(prev.Address(), prev.PkgPath(), previousProtocolFeeRate, protocolFeeRate)
}

// SetOrderDeadlines sets the positive duration range accepted for new orders.
func (l *limitOrderImpl) SetOrderDeadlines(_ int, rlm realm, minDuration, maxDuration int64) {
	prev := l.assertIsAdminCall(0, rlm)

	if minDuration <= 0 || maxDuration < minDuration {
		panic(makeErrorWithDetails(errInvalidConfig, "invalid order duration range").Error())
	}

	config := l.store.GetConfig()
	oldMin, oldMax := config.MinOrderDuration(), config.MaxOrderDuration()
	config.SetMinOrderDuration(minDuration)
	config.SetMaxOrderDuration(maxDuration)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "minOrderDuration", utils.FormatInt(oldMin), utils.FormatInt(minDuration))
	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxOrderDuration", utils.FormatInt(oldMax), utils.FormatInt(maxDuration))
}

// SetMaxCleanupBatchSize bounds examined records, not just successful refunds.
func (l *limitOrderImpl) SetMaxCleanupBatchSize(_ int, rlm realm, maxCleanupBatchSize int64) {
	prev := l.assertIsAdminCall(0, rlm)

	if maxCleanupBatchSize < 1 || maxCleanupBatchSize > maxCleanupBatchSizeLimit {
		panic(makeErrorWithDetails(errInvalidConfig, "maxCleanupBatchSize must be in [1, "+utils.FormatInt(maxCleanupBatchSizeLimit)+"]").Error())
	}

	config := l.store.GetConfig()
	old := config.MaxCleanupBatchSize()
	config.SetMaxCleanupBatchSize(maxCleanupBatchSize)

	emitConfigUpdated(prev.Address(), prev.PkgPath(), "maxCleanupBatchSize", utils.FormatInt(old), utils.FormatInt(maxCleanupBatchSize))
}
