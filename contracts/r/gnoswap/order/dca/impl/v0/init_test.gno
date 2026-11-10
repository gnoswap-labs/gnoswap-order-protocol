package impl

import (
	"errors"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	bptree "gno.land/p/nt/bptree/v0"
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
		{name: "next order id", has: func(s *mockDCAOrderStore) bool { return s.HasNextOrderID() }},
		{name: "config", has: func(s *mockDCAOrderStore) bool { return s.HasConfig() }},
		{name: "pending protocol fees", has: func(s *mockDCAOrderStore) bool { return s.HasPendingExecutionFees() }},
		{name: "execution logs", has: func(s *mockDCAOrderStore) bool { return s.HasExecutionLogs() }},
		{name: "order amounts by group", has: func(s *mockDCAOrderStore) bool { return s.HasOrderAmountsByGroup() }},
		{name: "token min amounts", has: func(s *mockDCAOrderStore) bool { return s.HasTokenMinAmountsPerExecution() }},
		{name: "pair price limits", has: func(s *mockDCAOrderStore) bool { return s.HasPairPriceLimits() }},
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

// failingStore is a mock store whose setter named failOn fails.
type failingStore struct {
	*mockDCAOrderStore
	failOn string
}

var errStoreWrite = errors.New("store write failed")

func (s *failingStore) fail(name string) error {
	if s.failOn == name {
		return errStoreWrite
	}

	return nil
}

func (s *failingStore) SetOrders(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("orders"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetOrders(0, rlm, v)
}

func (s *failingStore) SetOrdersByOwner(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("ordersByOwner"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetOrdersByOwner(0, rlm, v)
}

func (s *failingStore) SetGroups(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("groups"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetGroups(0, rlm, v)
}

func (s *failingStore) SetScheduledGroups(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("scheduledGroups"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetScheduledGroups(0, rlm, v)
}

func (s *failingStore) SetOrdersByGroup(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("ordersByGroup"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetOrdersByGroup(0, rlm, v)
}

func (s *failingStore) SetPendingExecutionFees(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("pendingExecutionFees"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetPendingExecutionFees(0, rlm, v)
}

func (s *failingStore) SetExecutionLogs(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("executionLogs"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetExecutionLogs(0, rlm, v)
}

func (s *failingStore) SetOrderAmountsByGroup(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("orderAmountsByGroup"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetOrderAmountsByGroup(0, rlm, v)
}

func (s *failingStore) SetTokenMinAmountsPerExecution(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("tokenMinAmountsPerExecution"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetTokenMinAmountsPerExecution(0, rlm, v)
}

func (s *failingStore) SetPairPriceLimits(_ int, rlm realm, v *bptree.BPTree) error {
	if err := s.fail("pairPriceLimits"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetPairPriceLimits(0, rlm, v)
}

func (s *failingStore) SetNextOrderID(_ int, rlm realm, id uint64) error {
	if err := s.fail("nextOrderID"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetNextOrderID(0, rlm, id)
}

func (s *failingStore) SetConfig(_ int, rlm realm, config *pdca.Config) error {
	if err := s.fail("config"); err != nil {
		return err
	}

	return s.mockDCAOrderStore.SetConfig(0, rlm, config)
}

func TestInitStoreDataFailures(cur realm, t *testing.T) {
	tests := []struct {
		name   string
		failOn string
	}{
		{name: "orders", failOn: "orders"},
		{name: "orders by owner", failOn: "ordersByOwner"},
		{name: "groups", failOn: "groups"},
		{name: "scheduled groups", failOn: "scheduledGroups"},
		{name: "orders by group", failOn: "ordersByGroup"},
		{name: "pending protocol fees", failOn: "pendingExecutionFees"},
		{name: "execution logs", failOn: "executionLogs"},
		{name: "order amounts by group", failOn: "orderAmountsByGroup"},
		{name: "token min amounts", failOn: "tokenMinAmountsPerExecution"},
		{name: "pair price limits", failOn: "pairPriceLimits"},
		{name: "next order id", failOn: "nextOrderID"},
		{name: "config", failOn: "config"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := &failingStore{mockDCAOrderStore: newMockDCAOrderStore(), failOn: tt.failOn}

			uassert.ErrorIs(t, initStoreData(0, cur, s), errStoreWrite)
		})
	}
}

func TestNewDCAOrderImpl(t *testing.T) {
	s := newMockDCAOrderStore()
	d := NewDCAOrderImpl(s).(*dcaOrderImpl)

	uassert.True(t, d.store == pdca.IDCAOrderStore(s), "the implementation uses the given store")
}
