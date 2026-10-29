package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/p/gnoswap/store/v1"
	urequire "gno.land/p/nt/urequire/v0"

	lo "gno.land/r/gnoswap/order/limit"
)

const initTestTokenPath = "gno.land/r/onbloc/foo.FOO"

func newInitializedLimitOrderStore(cur realm) plimit.ILimitOrderStore {
	orderStore := lo.NewLimitOrderStore(store.NewKVStore(cur.Address()))
	if err := initStoreData(0, cur, orderStore); err != nil {
		panic(err.Error())
	}

	return orderStore
}

// Crossing helpers mirror the proxy so testing.SetRealm is visible as Previous.
func setTestExecutionFeeRate(cur realm, implementation plimit.ILimitOrder, executionFeeRate int64) {
	implementation.SetExecutionFeeRate(0, cur, executionFeeRate)
}

func setTestMinMakingAmount(cur realm, implementation plimit.ILimitOrder, minMakingAmount int64) {
	implementation.SetMinMakingAmount(0, cur, minMakingAmount)
}

func setTestOrderDeadlines(cur realm, implementation plimit.ILimitOrder, minDuration, maxDuration int64) {
	implementation.SetOrderDeadlines(0, cur, minDuration, maxDuration)
}

func setTestMaxCleanupBatchSize(cur realm, implementation plimit.ILimitOrder, maxCleanupBatchSize int64) {
	implementation.SetMaxCleanupBatchSize(0, cur, maxCleanupBatchSize)
}

func setTestDustThreshold(cur realm, implementation plimit.ILimitOrder, dustThreshold int64) {
	implementation.SetDustThreshold(0, cur, dustThreshold)
}

func cleanupTestOrders(cur realm, implementation plimit.ILimitOrder, startAfter uint64, maxOrders int) (int, uint64) {
	return implementation.CleanupExpiredOrders(0, cur, startAfter, maxOrders)
}

func executeTestOrder(cur realm, implementation plimit.ILimitOrder, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	return implementation.ExecuteOrder(0, cur, orderID, amountIn, routeArr, quoteArr)
}

func createTestOrder(cur realm, implementation plimit.ILimitOrder, tokenIn, tokenOut string, making, taking, slippage, expiresAt int64) uint64 {
	return implementation.CreateOrder(0, cur, tokenIn, tokenOut, making, taking, slippage, expiresAt)
}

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
	orderStore := newInitializedLimitOrderStore(cur)
	config := orderStore.GetConfig()

	if got := config.ExecutionFeeRate(); got != 15 {
		t.Fatalf("default execution fee rate = %d, want 15", got)
	}

	if got := config.MinMakingAmount(); got != 100 {
		t.Fatalf("default minimum making amount = %d, want 100", got)
	}

	if got := config.DustThreshold(); got != 100 {
		t.Fatalf("default dust threshold = %d, want 100", got)
	}
}
