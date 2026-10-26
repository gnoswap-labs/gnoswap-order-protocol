package dca

import (
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	"gno.land/p/gnoswap/store/v1"
	bptree "gno.land/p/nt/bptree/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func newTestStore(cur realm) pdca.IDCAOrderStore {
	return NewDCAOrderStore(store.NewKVStore(cur.Address()))
}

func newTree() *bptree.BPTree {
	return NewBPTreeN(DefaultBPTreeFanout)
}

func TestStoreStartsEmpty(cur realm, t *testing.T) {
	tests := []struct {
		name string
		has  func(s pdca.IDCAOrderStore) bool
	}{
		{name: "orders", has: func(s pdca.IDCAOrderStore) bool { return s.HasOrders() }},
		{name: "orders by owner", has: func(s pdca.IDCAOrderStore) bool { return s.HasOrdersByOwner() }},
		{name: "orders by group", has: func(s pdca.IDCAOrderStore) bool { return s.HasOrdersByGroup() }},
		{name: "groups", has: func(s pdca.IDCAOrderStore) bool { return s.HasGroups() }},
		{name: "scheduled groups", has: func(s pdca.IDCAOrderStore) bool { return s.HasScheduledGroups() }},
		{name: "pending fees", has: func(s pdca.IDCAOrderStore) bool { return s.HasPendingFees() }},
		{name: "next order id", has: func(s pdca.IDCAOrderStore) bool { return s.HasNextOrderID() }},
		{name: "config", has: func(s pdca.IDCAOrderStore) bool { return s.HasConfig() }},
		{name: "executing flag", has: func(s pdca.IDCAOrderStore) bool { return s.IsExecuting() }},
		{name: "extension", has: func(s pdca.IDCAOrderStore) bool { return s.HasExtension("anything") }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.False(t, tt.has(newTestStore(cur)))
		})
	}
}

func TestStoreTrees(cur realm, t *testing.T) {
	tests := []struct {
		name string
		set  func(s pdca.IDCAOrderStore, rlm realm) error
		has  func(s pdca.IDCAOrderStore) bool
		get  func(s pdca.IDCAOrderStore) *bptree.BPTree
	}{
		{
			name: "orders",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetOrders(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasOrders() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrders() },
		},
		{
			name: "orders by owner",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetOrdersByOwner(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasOrdersByOwner() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrdersByOwner() },
		},
		{
			name: "orders by group",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetOrdersByGroup(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasOrdersByGroup() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrdersByGroup() },
		},
		{
			name: "groups",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetGroups(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasGroups() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetGroups() },
		},
		{
			name: "scheduled groups",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetScheduledGroups(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasScheduledGroups() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetScheduledGroups() },
		},
		{
			name: "pending fees",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetPendingFees(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasPendingFees() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetPendingFees() },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := newTestStore(cur)

			urequire.NoError(t, tt.set(s, cur))
			uassert.True(t, tt.has(s))
			uassert.Equal(t, 0, tt.get(s).Size())
		})
	}
}

func TestStoreValues(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		set      func(s pdca.IDCAOrderStore, rlm realm) error
		actual   func(s pdca.IDCAOrderStore) any
		expected any
	}{
		{
			name:     "next order id",
			set:      func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetNextOrderID(0, rlm, 7) },
			actual:   func(s pdca.IDCAOrderStore) any { return s.GetNextOrderID() },
			expected: uint64(7),
		},
		{
			name: "config",
			set: func(s pdca.IDCAOrderStore, rlm realm) error {
				return s.SetConfig(0, rlm, pdca.NewConfig(0, 2, 100, []int64{60}))
			},
			actual:   func(s pdca.IDCAOrderStore) any { return s.GetConfig().MinAmountPerExecution() },
			expected: int64(2),
		},
		{
			name:     "executing set",
			set:      func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetExecuting(0, rlm, true) },
			actual:   func(s pdca.IDCAOrderStore) any { return s.IsExecuting() },
			expected: true,
		},
		{
			name: "executing cleared",
			set: func(s pdca.IDCAOrderStore, rlm realm) error {
				if err := s.SetExecuting(0, rlm, true); err != nil {
					return err
				}
				return s.SetExecuting(0, rlm, false)
			},
			actual:   func(s pdca.IDCAOrderStore) any { return s.IsExecuting() },
			expected: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := newTestStore(cur)

			urequire.NoError(t, tt.set(s, cur))
			uassert.Equal(t, tt.expected, tt.actual(s))
		})
	}
}

func TestStoreRejectsNilValues(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		set           func(s pdca.IDCAOrderStore, rlm realm) error
		expectedError string
	}{
		{
			name:          "nil tree",
			set:           func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetOrders(0, rlm, nil) },
			expectedError: "orders is nil",
		},
		{
			name:          "nil config",
			set:           func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetConfig(0, rlm, nil) },
			expectedError: "config is nil",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.ErrorContains(t, tt.set(newTestStore(cur), cur), tt.expectedError)
		})
	}
}

func TestStoreRejectsSpoofedRealm(cur realm, t *testing.T) {
	tests := []struct {
		name string
		set  func(s pdca.IDCAOrderStore, rlm realm) error
		has  func(s pdca.IDCAOrderStore) bool
	}{
		{
			name: "tree",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetOrders(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasOrders() },
		},
		{
			name: "next order id",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetNextOrderID(0, rlm, 1) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasNextOrderID() },
		},
		{
			name: "config",
			set: func(s pdca.IDCAOrderStore, rlm realm) error {
				return s.SetConfig(0, rlm, pdca.NewConfig(0, 2, 100, []int64{60}))
			},
			has: func(s pdca.IDCAOrderStore) bool { return s.HasConfig() },
		},
		{
			name: "executing flag",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetExecuting(0, rlm, true) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.IsExecuting() },
		},
		{
			name: "extension",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetExtension(0, rlm, "k", 1) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasExtension("k") },
		},
		{
			name: "extension delete",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.DeleteExtension(0, rlm, "k") },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasExtension("k") },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := newTestStore(cur)

			uassert.ErrorContains(t, tt.set(s, cur.Previous()), ErrSpoofedRealm)
			uassert.False(t, tt.has(s))
		})
	}
}

func TestStoreExtensions(cur realm, t *testing.T) {
	tests := []struct {
		name  string
		key   string
		value any
	}{
		{name: "string value", key: "feature", value: "enabled"},
		{name: "int value", key: "version", value: 2},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := newTestStore(cur)

			urequire.NoError(t, s.SetExtension(0, cur, tt.key, tt.value))
			uassert.True(t, s.HasExtension(tt.key))

			value, err := s.GetExtension(tt.key)
			urequire.NoError(t, err)
			uassert.Equal(t, tt.value, value)

			urequire.NoError(t, s.DeleteExtension(0, cur, tt.key))
			uassert.False(t, s.HasExtension(tt.key))
		})
	}
}

func TestImplementationNotInitialized(cur realm, t *testing.T) {
	// Without a registered version the proxy refuses every call.
	tests := []struct {
		name string
		call func()
	}{
		{name: "config getter", call: func() { GetConfigJSON() }},
		{name: "order getter", call: func() { GetOrderJSON(1) }},
		{name: "group ids getter", call: func() { GetGroupIDs(0, 10) }},
		{name: "executable groups getter", call: func() { GetExecutableGroups("", 10) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.PanicsWithMessage(t, cur, "implementation is not initialized", tt.call)
		})
	}
}
