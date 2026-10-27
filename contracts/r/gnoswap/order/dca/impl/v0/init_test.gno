package impl

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func TestInitStoreDataCreatesState(cur realm, t *testing.T) {
	tests := []struct {
		name string
		has  func(s *mockDCAOrderStore) bool
	}{
		{name: "orders", has: func(s *mockDCAOrderStore) bool { return s.HasOrders() }},
		{name: "orders by owner", has: func(s *mockDCAOrderStore) bool { return s.HasOrdersByOwner() }},
		{name: "orders by group", has: func(s *mockDCAOrderStore) bool { return s.HasOrdersByGroup() }},
		{name: "groups", has: func(s *mockDCAOrderStore) bool { return s.HasGroups() }},
		{name: "scheduled groups", has: func(s *mockDCAOrderStore) bool { return s.HasScheduledGroups() }},
		{name: "pending creation fees", has: func(s *mockDCAOrderStore) bool { return s.HasPendingCreationFees() }},
		{name: "next order id", has: func(s *mockDCAOrderStore) bool { return s.HasNextOrderID() }},
		{name: "config", has: func(s *mockDCAOrderStore) bool { return s.HasConfig() }},
		{name: "pending protocol fees", has: func(s *mockDCAOrderStore) bool { return s.HasPendingProtocolFees() }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := newMockDCAOrderStore()
			urequire.NoError(t, initStoreData(0, cur, s))

			uassert.True(t, tt.has(s))
		})
	}
}

func TestInitStoreData(cur realm, t *testing.T) {
	tests := []struct {
		name                string
		rerun               bool
		expectedMinAmount   int64
		expectedNextOrderID uint64
		expectedIntervals   int
	}{
		{
			name:                "fresh store gets the defaults",
			rerun:               false,
			expectedMinAmount:   defaultMinAmountPerExecution,
			expectedNextOrderID: 1,
			expectedIntervals:   len(defaultAllowedIntervals()),
		},
		{
			// A later version re-runs the initializer on the shared store.
			name:                "re-running keeps existing state",
			rerun:               true,
			expectedMinAmount:   42,
			expectedNextOrderID: 9,
			expectedIntervals:   len(defaultAllowedIntervals()),
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := newMockDCAOrderStore()
			urequire.NoError(t, initStoreData(0, cur, s))

			if tt.rerun {
				s.GetConfig().SetMinAmountPerExecution(42)
				s.SetNextOrderID(0, cur, 9)
				urequire.NoError(t, initStoreData(0, cur, s))
			}

			uassert.Equal(t, tt.expectedMinAmount, s.GetConfig().MinAmountPerExecution())
			uassert.Equal(t, tt.expectedNextOrderID, s.GetNextOrderID())
			uassert.Equal(t, tt.expectedIntervals, len(s.GetConfig().AllowedIntervals()))
		})
	}
}
