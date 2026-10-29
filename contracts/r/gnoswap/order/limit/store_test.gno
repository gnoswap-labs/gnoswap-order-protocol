package limit

import (
	"chain"
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/p/gnoswap/store/v1"
	bptree "gno.land/p/nt/bptree/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func newTestStore(cur realm) plimit.ILimitOrderStore {
	return NewLimitOrderStore(store.NewKVStore(cur.Address()))
}

func newTree() *bptree.BPTree {
	return NewBPTreeN(plimit.DefaultBPTreeFanout)
}

func newTestConfig() *plimit.Config {
	return plimit.NewConfig(
		50,
		100,
		300,
		2592000,
		100,
		100,
	)
}

func TestStoreRejectsNilValues(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		set           func(s plimit.ILimitOrderStore, rlm realm) error
		has           func(s plimit.ILimitOrderStore) bool
		expectedError string
	}{
		{
			name:          "nil orders tree",
			set:           func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetOrders(0, rlm, nil) },
			has:           func(s plimit.ILimitOrderStore) bool { return s.HasOrders() },
			expectedError: "orders is nil",
		},
		{
			name:          "nil owner index tree",
			set:           func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetOrdersByOwner(0, rlm, nil) },
			has:           func(s plimit.ILimitOrderStore) bool { return s.HasOrdersByOwner() },
			expectedError: "ordersByOwner is nil",
		},
		{
			name:          "nil pending execution fee tree",
			set:           func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetPendingExecutionFees(0, rlm, nil) },
			has:           func(s plimit.ILimitOrderStore) bool { return s.HasPendingExecutionFees() },
			expectedError: "pendingExecutionFees is nil",
		},
		{
			name:          "nil config",
			set:           func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetConfig(0, rlm, nil) },
			has:           func(s plimit.ILimitOrderStore) bool { return s.HasConfig() },
			expectedError: "config is nil",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			s := newTestStore(cur)

			uassert.ErrorContains(t, tt.set(s, cur), tt.expectedError)
			uassert.False(t, tt.has(s))
		})
	}
}

func TestStoreRejectsSpoofedRealm(cur realm, t *testing.T) {
	tests := []struct {
		name string
		set  func(s plimit.ILimitOrderStore, rlm realm) error
		has  func(s plimit.ILimitOrderStore) bool
	}{
		{
			name: "orders tree",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetOrders(0, rlm, newTree()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasOrders() },
		},
		{
			name: "owner index tree",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetOrdersByOwner(0, rlm, newTree()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasOrdersByOwner() },
		},
		{
			name: "pending execution fee tree",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetPendingExecutionFees(0, rlm, newTree()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasPendingExecutionFees() },
		},
		{
			name: "next order id",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetNextOrderID(0, rlm, 1) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasNextOrderID() },
		},
		{
			name: "config",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetConfig(0, rlm, newTestConfig()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasConfig() },
		},
		{
			name: "extension",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetExtension(0, rlm, "k", 1) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasExtension("k") },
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

func TestStoreDeleteExtensionRejectsSpoofedRealm(cur realm, t *testing.T) {
	s := newTestStore(cur)
	urequire.NoError(t, s.SetExtension(0, cur, "k", 1))

	uassert.ErrorContains(t, s.DeleteExtension(0, cur.Previous(), "k"), ErrSpoofedRealm)
	uassert.True(t, s.HasExtension("k"))
}

// A code realm outside the store's write ACL must not write,
// even when it passes its own current realm.
func TestStoreRejectsUnauthorizedRealm(cur realm, t *testing.T) {
	foreign := NewLimitOrderStore(store.NewKVStore(chain.PackageAddress("gno.land/r/gnoswap/order/limit_foreign")))

	tests := []struct {
		name string
		set  func(s plimit.ILimitOrderStore, rlm realm) error
		has  func(s plimit.ILimitOrderStore) bool
	}{
		{
			name: "orders tree",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetOrders(0, rlm, newTree()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasOrders() },
		},
		{
			name: "owner index tree",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetOrdersByOwner(0, rlm, newTree()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasOrdersByOwner() },
		},
		{
			name: "next order ID",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetNextOrderID(0, rlm, 1) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasNextOrderID() },
		},
		{
			name: "pending execution fee tree",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetPendingExecutionFees(0, rlm, newTree()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasPendingExecutionFees() },
		},
		{
			name: "config",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetConfig(0, rlm, newTestConfig()) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasConfig() },
		},
		{
			name: "extension",
			set:  func(s plimit.ILimitOrderStore, rlm realm) error { return s.SetExtension(0, rlm, "k", 1) },
			has:  func(s plimit.ILimitOrderStore) bool { return s.HasExtension("k") },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.ErrorContains(t, tt.set(foreign, cur), store.ErrWritePermissionDenied)
			uassert.False(t, tt.has(foreign))
		})
	}

	uassert.ErrorContains(t, foreign.DeleteExtension(0, cur, "k"), store.ErrWritePermissionDenied)
	uassert.False(t, foreign.HasExtension("k"))
}

// Extensions are namespaced, so they cannot overwrite the fixed layout.
func TestStoreExtensionDoesNotShadowLayoutKey(cur realm, t *testing.T) {
	s := newTestStore(cur)

	urequire.NoError(t, s.SetNextOrderID(0, cur, 3))
	urequire.NoError(t, s.SetExtension(0, cur, StoreKeyNextOrderID.String(), uint64(99)))

	uassert.Equal(t, uint64(3), s.GetNextOrderID())
}

func TestStoreRetainsConfigDustThreshold(cur realm, t *testing.T) {
	s := newTestStore(cur)
	config := newTestConfig()
	config.SetDustThreshold(37)
	urequire.NoError(t, s.SetConfig(0, cur, config))

	if got := s.GetConfig().DustThreshold(); got != 37 {
		t.Fatalf("stored dust threshold = %d, want 37", got)
	}
}
