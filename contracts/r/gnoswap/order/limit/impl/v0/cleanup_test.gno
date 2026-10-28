package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	_ "gno.land/r/gnoswap/common/v1"
)

func TestCleanupExpiredOrdersCursorOrderingAndBatchBounds(cur realm, t *testing.T) {
	tests := []struct {
		name                string
		startAfter          uint64
		maxOrders           int
		maxCleanupBatchSize int64
		expectedCursor      uint64
	}{
		{name: "caller limit bounds first page", startAfter: 0, maxOrders: 1, maxCleanupBatchSize: 2, expectedCursor: 2},
		{name: "configured batch bounds first page", startAfter: 0, maxOrders: 3, maxCleanupBatchSize: 1, expectedCursor: 2},
		{name: "middle page starts after cursor", startAfter: 2, maxOrders: 1, maxCleanupBatchSize: 2, expectedCursor: 7},
		{name: "last pending order exhausts scan", startAfter: 7, maxOrders: 1, maxCleanupBatchSize: 2, expectedCursor: 0},
		{name: "cursor after all orders", startAfter: 10, maxOrders: 1, maxCleanupBatchSize: 2, expectedCursor: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			orderStore.GetConfig().SetMaxCleanupBatchSize(tt.maxCleanupBatchSize)

			owner := testutils.TestAddress("limit-cleanup-owner")
			for _, id := range []uint64{10, 2, 7} {
				order, err := plimit.NewOrder(id, owner, "in", "out", 20, 1, 0, 0, 100, time.Now().Unix()+3600)
				if err != nil {
					t.Fatalf("NewOrder(%d) error = %v", id, err)
				}

				orderStore.GetOrders().Set(plimit.OrderKey(id), order)
				orderStore.GetOrdersByOwner().Set(plimit.OwnerOrderKey(owner, id), id)
			}

			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("limit-cleanup-caller")))

			expired, cursor := cleanupTestOrders(cross(cur), implementation, tt.startAfter, tt.maxOrders)
			if expired != 0 || cursor != tt.expectedCursor {
				t.Fatalf("CleanupExpiredOrders(%d, %d) = (%d, %d), want (0, %d)", tt.startAfter, tt.maxOrders, expired, cursor, tt.expectedCursor)
			}

			for _, id := range []uint64{2, 7, 10} {
				if orderStore.GetOrders().Get(plimit.OrderKey(id)) == nil {
					t.Fatalf("unexpired order %d was removed during cleanup", id)
				}
			}
		})
	}
}

func TestCleanupExpiredOrdersIgnoresNonpositiveBatchSizes(cur realm, t *testing.T) {
	for _, tt := range []struct {
		name      string
		maxOrders int
	}{
		{name: "zero batch", maxOrders: 0},
		{name: "negative batch", maxOrders: -1},
	} {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("limit-cleanup-caller")))

			expired, cursor := cleanupTestOrders(cross(cur), implementation, 0, tt.maxOrders)
			if expired != 0 || cursor != 0 {
				t.Fatalf("CleanupExpiredOrders with maxOrders %d = (%d, %d), want (0, 0)", tt.maxOrders, expired, cursor)
			}
		})
	}
}
