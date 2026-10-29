package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func TestInitStoreDataPreservesExistingOrderState(cur realm, t *testing.T) {
	orderStore := newInitializedLimitOrderStore(cur)
	order, err := plimit.NewOrder(7, address("g1owner"), initTestTokenPath, "gno.land/r/onbloc/bar.BAR", 20, 3, 0, 0, 100, 200)
	urequire.NoError(t, err)

	orderStore.GetOrders().Set(plimit.OrderKey(7), order)
	orderStore.GetOrdersByOwner().Set(plimit.OwnerOrderKey(order.Owner(), 7), uint64(7))
	orderStore.GetPendingExecutionFees().Set(initTestTokenPath, int64(19))
	urequire.NoError(t, orderStore.SetNextOrderID(0, cur, 8))
	urequire.NoError(t, orderStore.GetConfig().SetExecutionFeeRate(17))
	orderStore.GetConfig().SetDustThreshold(27)

	urequire.NoError(t, initStoreData(0, cur, orderStore))

	storedOrder, ok := orderStore.GetOrders().Get(plimit.OrderKey(7)).(*plimit.Order)
	if !ok || storedOrder.ID() != 7 || storedOrder.MakingAmount() != 20 {
		t.Fatalf("order state changed across initialization")
	}

	ownerValue := orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(order.Owner(), 7))

	ownerID, ok := ownerValue.(uint64)
	if !ok || ownerID != 7 {
		t.Fatalf("owner index value = %v, want order ID 7", ownerValue)
	}

	feeValue := orderStore.GetPendingExecutionFees().Get(initTestTokenPath)

	pendingFee, ok := feeValue.(int64)
	if !ok || pendingFee != 19 {
		t.Fatalf("pending execution fee = %v, want 19", feeValue)
	}

	config := orderStore.GetConfig()
	if orderStore.GetNextOrderID() != 8 || config.ExecutionFeeRate() != 17 || config.DustThreshold() != 27 {
		t.Fatalf("next ID/config changed across initialization: got (%d, %d, %d), want (8, 17, 27)", orderStore.GetNextOrderID(), config.ExecutionFeeRate(), config.DustThreshold())
	}
}

func TestInitStoreDataUsesConfigDefaults(cur realm, t *testing.T) {
	config := newInitializedLimitOrderStore(cur).GetConfig()
	tests := []struct {
		name string
		got  int64
		want int64
	}{
		{name: "execution fee rate", got: config.ExecutionFeeRate(), want: 15},
		{name: "minimum making amount", got: config.MinMakingAmount(), want: 100},
		{name: "dust threshold", got: config.DustThreshold(), want: 100},
		{name: "minimum order duration", got: config.MinOrderDuration(), want: 300},
		{name: "maximum order duration", got: config.MaxOrderDuration(), want: 2_592_000},
		{name: "maximum cleanup batch size", got: config.MaxCleanupBatchSize(), want: 100},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.Equal(t, tt.want, tt.got)
		})
	}
}
