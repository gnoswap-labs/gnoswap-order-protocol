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
	return NewBPTreeN(16)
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
		{name: "next order id", has: func(s pdca.IDCAOrderStore) bool { return s.HasNextOrderID() }},
		{name: "config", has: func(s pdca.IDCAOrderStore) bool { return s.HasConfig() }},
		{name: "executing flag", has: func(s pdca.IDCAOrderStore) bool { return s.IsExecuting() }},
		{name: "pending protocol fees", has: func(s pdca.IDCAOrderStore) bool { return s.HasPendingExecutionFees() }},
		{name: "execution logs", has: func(s pdca.IDCAOrderStore) bool { return s.HasExecutionLogs() }},
		{name: "whitelisted pools", has: func(s pdca.IDCAOrderStore) bool { return s.HasWhitelistedPools() }},
		{name: "order amounts by group", has: func(s pdca.IDCAOrderStore) bool { return s.HasOrderAmountsByGroup() }},
		{name: "token min amounts", has: func(s pdca.IDCAOrderStore) bool { return s.HasTokenMinAmountsPerExecution() }},
		{name: "pair price limits", has: func(s pdca.IDCAOrderStore) bool { return s.HasPairPriceLimits() }},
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
			name: "pending protocol fees",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetPendingExecutionFees(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasPendingExecutionFees() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetPendingExecutionFees() },
		},
		{
			name: "execution logs",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetExecutionLogs(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasExecutionLogs() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetExecutionLogs() },
		},
		{
			name: "whitelisted pools",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetWhitelistedPools(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasWhitelistedPools() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetWhitelistedPools() },
		},
		{
			name: "order amounts by group",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetOrderAmountsByGroup(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasOrderAmountsByGroup() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrderAmountsByGroup() },
		},
		{
			name: "token min amounts",
			set: func(s pdca.IDCAOrderStore, rlm realm) error {
				return s.SetTokenMinAmountsPerExecution(0, rlm, newTree())
			},
			has: func(s pdca.IDCAOrderStore) bool { return s.HasTokenMinAmountsPerExecution() },
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetTokenMinAmountsPerExecution() },
		},
		{
			name: "pair price limits",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetPairPriceLimits(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasPairPriceLimits() },
			get:  func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetPairPriceLimits() },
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
				return s.SetConfig(0, rlm, pdca.NewConfig(2, 100, []int64{60}))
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
				return s.SetConfig(0, rlm, pdca.NewConfig(2, 100, []int64{60}))
			},
			has: func(s pdca.IDCAOrderStore) bool { return s.HasConfig() },
		},
		{
			name: "executing flag",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetExecuting(0, rlm, true) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.IsExecuting() },
		},
		{
			name: "pending protocol fees",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetPendingExecutionFees(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasPendingExecutionFees() },
		},
		{
			name: "execution logs",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetExecutionLogs(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasExecutionLogs() },
		},
		{
			name: "whitelisted pools",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetWhitelistedPools(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasWhitelistedPools() },
		},
		{
			name: "order amounts by group",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetOrderAmountsByGroup(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasOrderAmountsByGroup() },
		},
		{
			name: "token min amounts",
			set: func(s pdca.IDCAOrderStore, rlm realm) error {
				return s.SetTokenMinAmountsPerExecution(0, rlm, newTree())
			},
			has: func(s pdca.IDCAOrderStore) bool { return s.HasTokenMinAmountsPerExecution() },
		},
		{
			name: "pair price limits",
			set:  func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetPairPriceLimits(0, rlm, newTree()) },
			has:  func(s pdca.IDCAOrderStore) bool { return s.HasPairPriceLimits() },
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

// newTestStoreWithKV returns a store and the KV store it wraps,
// so tests can write values the store API never writes.
func newTestStoreWithKV(cur realm) (pdca.IDCAOrderStore, store.KVStore) {
	kv := store.NewKVStore(cur.Address())
	return NewDCAOrderStore(kv), kv
}

func TestStoreKeys(t *testing.T) {
	tests := []struct {
		key      StoreKey
		expected string
	}{
		{key: StoreKeyOrders, expected: "orders"},
		{key: StoreKeyOrdersByOwner, expected: "ordersByOwner"},
		{key: StoreKeyGroups, expected: "groups"},
		{key: StoreKeyScheduledGroups, expected: "scheduledGroups"},
		{key: StoreKeyNextOrderID, expected: "nextOrderID"},
		{key: StoreKeyConfig, expected: "config"},
		{key: StoreKeyExecuting, expected: "executing"},
		{key: StoreKeyOrdersByGroup, expected: "ordersByGroup"},
		{key: StoreKeyPendingExecutionFees, expected: "pendingExecutionFees"},
		{key: StoreKeyExecutionLogs, expected: "executionLogs"},
		{key: StoreKeyWhitelistedPools, expected: "whitelistedPools"},
		{key: StoreKeyOrderAmountsByGroup, expected: "orderAmountsByGroup"},
	}

	for _, tt := range tests {
		t.Run(tt.expected, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.key.String())
		})
	}
}

func TestNewBPTreeN(t *testing.T) {
	tree := NewBPTreeN(4)
	for _, key := range []string{"c", "a", "e", "b", "d"} {
		tree.Set(key, key)
	}

	uassert.Equal(t, 5, tree.Size())
	key, _ := tree.GetByIndex(0)
	uassert.Equal(t, "a", key)
}

// storeTreeGetters lists every tree getter with the key it reads.
func storeTreeGetters() []struct {
	key StoreKey
	get func(s pdca.IDCAOrderStore) *bptree.BPTree
	set func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error
} {
	return []struct {
		key StoreKey
		get func(s pdca.IDCAOrderStore) *bptree.BPTree
		set func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error
	}{
		{
			key: StoreKeyOrders,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrders() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error { return s.SetOrders(0, rlm, tree) },
		},
		{
			key: StoreKeyOrdersByOwner,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrdersByOwner() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error {
				return s.SetOrdersByOwner(0, rlm, tree)
			},
		},
		{
			key: StoreKeyOrdersByGroup,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrdersByGroup() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error {
				return s.SetOrdersByGroup(0, rlm, tree)
			},
		},
		{
			key: StoreKeyGroups,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetGroups() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error { return s.SetGroups(0, rlm, tree) },
		},
		{
			key: StoreKeyScheduledGroups,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetScheduledGroups() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error {
				return s.SetScheduledGroups(0, rlm, tree)
			},
		},
		{
			key: StoreKeyPendingExecutionFees,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetPendingExecutionFees() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error {
				return s.SetPendingExecutionFees(0, rlm, tree)
			},
		},
		{
			key: StoreKeyExecutionLogs,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetExecutionLogs() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error {
				return s.SetExecutionLogs(0, rlm, tree)
			},
		},
		{
			key: StoreKeyWhitelistedPools,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetWhitelistedPools() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error {
				return s.SetWhitelistedPools(0, rlm, tree)
			},
		},
		{
			key: StoreKeyOrderAmountsByGroup,
			get: func(s pdca.IDCAOrderStore) *bptree.BPTree { return s.GetOrderAmountsByGroup() },
			set: func(s pdca.IDCAOrderStore, rlm realm, tree *bptree.BPTree) error {
				return s.SetOrderAmountsByGroup(0, rlm, tree)
			},
		},
	}
}

func TestStoreTreeEdgeCases(cur realm, t *testing.T) {
	for _, tree := range storeTreeGetters() {
		t.Run(tree.key.String()+" missing", func(cur realm, t *testing.T) {
			s, _ := newTestStoreWithKV(cur)

			uassert.PanicsContains(t, cur, "key not found", func() { tree.get(s) })
		})

		t.Run(tree.key.String()+" of another type", func(cur realm, t *testing.T) {
			s, kv := newTestStoreWithKV(cur)
			urequire.NoError(t, kv.Set(0, cur, tree.key.String(), "not a tree"))

			uassert.PanicsContains(t, cur, "cast string to *bptree.BPTree", func() { tree.get(s) })
		})

		t.Run(tree.key.String()+" stored as nil", func(cur realm, t *testing.T) {
			s, kv := newTestStoreWithKV(cur)
			urequire.NoError(t, kv.Set(0, cur, tree.key.String(), (*bptree.BPTree)(nil)))

			uassert.PanicsWithMessage(t, cur, tree.key.String()+" is nil", func() { tree.get(s) })
		})

		t.Run(tree.key.String()+" nil", func(cur realm, t *testing.T) {
			s, _ := newTestStoreWithKV(cur)

			uassert.ErrorContains(t, tree.set(s, cur, nil), tree.key.String()+" is nil")
		})

		t.Run(tree.key.String()+" spoofed realm", func(cur realm, t *testing.T) {
			s, kv := newTestStoreWithKV(cur)

			uassert.ErrorContains(t, tree.set(s, cur.Previous(), newTree()), ErrSpoofedRealm)
			uassert.False(t, kv.Has(tree.key.String()))
		})

		t.Run(tree.key.String()+" replaced", func(cur realm, t *testing.T) {
			s, _ := newTestStoreWithKV(cur)
			first := newTree()
			second := newTree()
			second.Set("k", 1)

			urequire.NoError(t, tree.set(s, cur, first))
			urequire.NoError(t, tree.set(s, cur, second))
			uassert.Equal(t, 1, tree.get(s).Size())
		})
	}
}

func TestStoreValueEdgeCases(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		key           StoreKey
		value         any
		read          func(s pdca.IDCAOrderStore)
		expectedPanic string
	}{
		{
			name:          "missing next order id",
			read:          func(s pdca.IDCAOrderStore) { s.GetNextOrderID() },
			expectedPanic: "key not found",
		},
		{
			name:          "next order id of another type",
			key:           StoreKeyNextOrderID,
			value:         "1",
			read:          func(s pdca.IDCAOrderStore) { s.GetNextOrderID() },
			expectedPanic: "cast string to uint64",
		},
		{
			name:          "next order id of a signed type",
			key:           StoreKeyNextOrderID,
			value:         int64(1),
			read:          func(s pdca.IDCAOrderStore) { s.GetNextOrderID() },
			expectedPanic: "failed to cast",
		},
		{
			name:          "missing config",
			read:          func(s pdca.IDCAOrderStore) { s.GetConfig() },
			expectedPanic: "key not found",
		},
		{
			name:          "config of another type",
			key:           StoreKeyConfig,
			value:         "config",
			read:          func(s pdca.IDCAOrderStore) { s.GetConfig() },
			expectedPanic: "failed to cast config: string",
		},
		{
			name:          "nil config",
			key:           StoreKeyConfig,
			value:         (*pdca.Config)(nil),
			read:          func(s pdca.IDCAOrderStore) { s.GetConfig() },
			expectedPanic: "failed to cast config",
		},
		{
			name:          "executing flag of another type",
			key:           StoreKeyExecuting,
			value:         "true",
			read:          func(s pdca.IDCAOrderStore) { s.IsExecuting() },
			expectedPanic: "cast string to bool",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s, kv := newTestStoreWithKV(cur)
			if tt.key != "" {
				urequire.NoError(t, kv.Set(0, cur, tt.key.String(), tt.value))
			}

			uassert.PanicsContains(t, cur, tt.expectedPanic, func() { tt.read(s) })
		})
	}
}

func TestStoreValueBounds(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		set      func(s pdca.IDCAOrderStore, rlm realm) error
		actual   func(s pdca.IDCAOrderStore) any
		expected any
	}{
		{
			name:     "next order id zero",
			set:      func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetNextOrderID(0, rlm, 0) },
			actual:   func(s pdca.IDCAOrderStore) any { return s.GetNextOrderID() },
			expected: uint64(0),
		},
		{
			name:     "next order id max",
			set:      func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetNextOrderID(0, rlm, ^uint64(0)) },
			actual:   func(s pdca.IDCAOrderStore) any { return s.GetNextOrderID() },
			expected: ^uint64(0),
		},
		{
			name: "next order id overwritten",
			set: func(s pdca.IDCAOrderStore, rlm realm) error {
				if err := s.SetNextOrderID(0, rlm, 5); err != nil {
					return err
				}

				return s.SetNextOrderID(0, rlm, 6)
			},
			actual:   func(s pdca.IDCAOrderStore) any { return s.GetNextOrderID() },
			expected: uint64(6),
		},
		{
			name:     "executing flag stored as false",
			set:      func(s pdca.IDCAOrderStore, rlm realm) error { return s.SetExecuting(0, rlm, false) },
			actual:   func(s pdca.IDCAOrderStore) any { return s.HasNextOrderID() || s.IsExecuting() },
			expected: false,
		},
		{
			name: "config stores the given object",
			set: func(s pdca.IDCAOrderStore, rlm realm) error {
				config := pdca.NewConfig(1, 2, []int64{60, 3600})
				config.SetMaxClaimBatchSize(9)

				return s.SetConfig(0, rlm, config)
			},
			actual:   func(s pdca.IDCAOrderStore) any { return s.GetConfig().MaxClaimBatchSize() },
			expected: int64(9),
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
