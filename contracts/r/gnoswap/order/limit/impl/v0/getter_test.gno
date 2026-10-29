package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func TestOrderGettersReturnDetachedAccounting(cur realm, t *testing.T) {
	orderStore := newInitializedLimitOrderStore(cur)
	stored, err := plimit.NewOrder(4, address("g1owner"), "in", "out", 20, 1, 0, 0, 100, 200)
	urequire.NoError(t, err)
	orderStore.GetOrders().Set(plimit.OrderKey(4), stored)

	implementation := NewLimitOrderImpl(orderStore)

	gotByID := implementation.GetOrder(4)
	if gotByID == nil {
		t.Fatalf("GetOrder(4) returned nil for a pending order")
	}

	if err := gotByID.ApplyFill(5, 1, 101); err != nil {
		t.Fatalf("mutating GetOrder result failed: %v", err)
	}

	gotByTree, ok := implementation.GetOrders().Get(plimit.OrderKey(4)).(*plimit.Order)
	if !ok {
		t.Fatalf("GetOrders() omitted the pending order")
	}

	if err := gotByTree.ApplyFill(5, 1, 102); err != nil {
		t.Fatalf("mutating GetOrders result failed: %v", err)
	}

	if stored.FilledInput() != 0 || stored.GrossOutput() != 0 {
		t.Fatalf("mutating a getter result changed stored accounting")
	}

	if missing := implementation.GetOrder(99); missing != nil {
		t.Fatalf("GetOrder(99) = %v, want nil for an absent order", missing.ID())
	}
}
