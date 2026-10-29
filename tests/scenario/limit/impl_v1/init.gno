package impl

import (
	plimit "gno.land/p/gnoswap/order/limit/v0"

	lo "gno.land/r/gnoswap/order/limit"
)

func init(cur realm) {
	lo.RegisterInitializer(cross(cur), func(_ int, rlm realm, orderStore plimit.ILimitOrderStore) plimit.ILimitOrder {
		recordInitialize(cross(rlm))

		if err := initStoreData(0, rlm, orderStore); err != nil {
			panic(err.Error())
		}

		return NewLimitOrderImpl(orderStore)
	})
}

// initializeCount is the number of times the proxy ran this
// implementation's initializer, once per UpgradeImpl to this path;
// registering at init does not run it.
var initializeCount int

// InitializeCount returns how many times the proxy ran the initializer.
func InitializeCount() int {
	return initializeCount
}

func recordInitialize(cur realm) {
	initializeCount++
}

func initStoreData(_ int, rlm realm, s plimit.ILimitOrderStore) error {
	if !s.HasOrders() {
		if err := s.SetOrders(0, rlm, lo.NewBPTreeN(plimit.DefaultBPTreeFanout)); err != nil {
			return err
		}
	}

	if !s.HasOrdersByOwner() {
		if err := s.SetOrdersByOwner(0, rlm, lo.NewBPTreeN(plimit.DefaultBPTreeFanout)); err != nil {
			return err
		}
	}

	if !s.HasPendingExecutionFees() {
		if err := s.SetPendingExecutionFees(0, rlm, lo.NewBPTreeN(plimit.DefaultBPTreeFanout)); err != nil {
			return err
		}
	}

	if !s.HasNextOrderID() {
		if err := s.SetNextOrderID(0, rlm, 1); err != nil {
			return err
		}
	}

	if !s.HasConfig() {
		config := plimit.NewConfig(
			defaultExecutionFeeRate,
			defaultMinMakingAmount,
			defaultMinOrderDuration,
			defaultMaxOrderDuration,
			defaultMaxCleanupBatchSize,
			defaultDustThreshold,
		)
		if err := s.SetConfig(0, rlm, config); err != nil {
			return err
		}
	}

	return nil
}
