package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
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

func TestLimitTreeTraversalReturnsDetachedOrders(cur realm, t *testing.T) {
	for _, method := range []string{"GetByIndex", "Iterate", "ReverseIterate", "IterateByOffset", "ReverseIterateByOffset"} {
		t.Run(method, func(cur realm, t *testing.T) {
			s := newInitializedLimitOrderStore(cur)
			stored, err := plimit.NewOrder(7, unitAlice, unitFooPath, unitBarPath, 1000, 500, 0, 15, 100, 200)
			urequire.NoError(t, err)
			s.GetOrders().Set(plimit.OrderKey(7), stored)
			implementation := NewLimitOrderImpl(s)
			tree := implementation.GetOrders()

			var exposed *plimit.Order

			visit := func(_ string, value any) bool {
				exposed = value.(*plimit.Order)
				return true
			}

			switch method {
			case "GetByIndex":
				_, value := tree.GetByIndex(0)
				exposed = value.(*plimit.Order)
			case "Iterate":
				tree.Iterate("", "", visit)
			case "ReverseIterate":
				tree.ReverseIterate("", "", visit)
			case "IterateByOffset":
				tree.IterateByOffset(0, 1, visit)
			case "ReverseIterateByOffset":
				tree.ReverseIterateByOffset(0, 1, visit)
			}

			urequire.NotNil(t, exposed)
			uassert.Equal(t, int64(1000), exposed.RefundInput())
			uassert.Equal(t, int64(0), implementation.GetOrder(7).RefundedInput())
			uassert.Equal(t, int64(1000), implementation.GetOrder(7).RemainingInput())
		})
	}
}

func TestLimitGetConfigCannotChangePolicy(cur realm, t *testing.T) {
	s := newInitializedLimitOrderStore(cur)
	s.GetConfig().SetMinMakingAmount(321)
	urequire.NoError(t, s.GetConfig().SetExecutionFeeRate(23))
	implementation := NewLimitOrderImpl(s)
	exposed := implementation.GetConfig()
	exposed.SetMinMakingAmount(1)
	urequire.NoError(t, exposed.SetExecutionFeeRate(1000))
	uassert.Equal(t, int64(321), implementation.GetConfig().MinMakingAmount())
	uassert.Equal(t, int64(23), implementation.GetConfig().ExecutionFeeRate())
}

func TestLimitStoreGetters(cur realm, t *testing.T) {
	s := newInitializedLimitOrderStore(cur)
	stored, err := plimit.NewOrder(4, unitAlice, unitFooPath, unitBarPath, 1000, 500, 0, 15, 100, 200)
	urequire.NoError(t, err)
	s.GetOrders().Set(plimit.OrderKey(4), stored)
	s.GetPendingExecutionFees().Set(unitBarPath, int64(7))
	urequire.NoError(t, s.SetNextOrderID(0, cur, 5))
	implementation := NewLimitOrderImpl(s)

	tests := []struct {
		name     string
		actual   func() any
		expected any
	}{
		{name: "next order id", actual: func() any { return implementation.GetNextOrderID() }, expected: uint64(5)},
		{name: "pending order exists", actual: func() any { return implementation.ExistsOrder(4) }, expected: true},
		{name: "absent order", actual: func() any { return implementation.ExistsOrder(99) }, expected: false},
		{name: "pending execution fees size", actual: func() any { return implementation.GetPendingExecutionFees().Size() }, expected: 1},
		{name: "pending execution fee entry", actual: func() any { return implementation.GetPendingExecutionFees().Get(unitBarPath) }, expected: int64(7)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual())
		})
	}

	uassert.PanicsWithMessage(t, cur, "Set operation not supported on ReadOnlyTree", func() {
		implementation.GetPendingExecutionFees().Set(unitBarPath, int64(0))
	})
}
