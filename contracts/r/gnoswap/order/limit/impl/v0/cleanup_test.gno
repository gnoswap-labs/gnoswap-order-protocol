package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"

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

func TestCleanupExpiredOrdersRefundMixedOwnersAndCountUnexpiredRecords(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	var startAfter uint64

	lo.GetOrders().Iterate("", "", func(_ string, value any) bool {
		order := value.(*plimit.Order)
		if order.ID() > startAfter {
			startAfter = order.ID()
		}

		return false
	})

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetOrderDeadlines(cross(cur), 1, originalConfig.MaxOrderDuration())
	lo.SetMaxCleanupBatchSize(cross(cur), 2)

	expiredAt := time.Now().Unix() + 10
	unexpiredAt := time.Now().Unix() + 3600
	aliceBefore := foo.BalanceOf(unitAlice)
	bobBefore := foo.BalanceOf(unitBob)
	escrowBefore := foo.BalanceOf(lo.Address())

	aliceExpiredID := unitCreate(cur, unitAlice, 300, 100, expiredAt)
	bobUnexpiredID := unitCreate(cur, unitBob, 500, 100, unexpiredAt)
	bobExpiredID := unitCreate(cur, unitBob, 700, 100, expiredAt)
	aliceUnexpiredID := unitCreate(cur, unitAlice, 200, 100, unexpiredAt)

	testing.SkipHeights(3)

	if now := time.Now().Unix(); now <= expiredAt {
		testing.SkipHeights((expiredAt-now)/5 + 1)
	}

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("limit-cleanup-user")))

	expired, cursor := lo.CleanupExpiredOrders(cross(cur), startAfter, 10)
	if expired != 1 || cursor != bobUnexpiredID {
		t.Fatalf("first cleanup page = (%d, %d), want (1, %d)", expired, cursor, bobUnexpiredID)
	}

	if got := foo.BalanceOf(unitAlice) - aliceBefore; got != 300 {
		t.Fatalf("Alice refund after first page = %d, want 300", got)
	}

	if got := foo.BalanceOf(unitBob); got != bobBefore {
		t.Fatalf("Bob balance after first page = %d, want unchanged %d", got, bobBefore)
	}

	if got := foo.BalanceOf(lo.Address()) - escrowBefore; got != 1_400 {
		t.Fatalf("proxy escrow after first page = %d, want 1400", got)
	}

	if lo.GetOrder(aliceExpiredID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, aliceExpiredID)) != nil {
		t.Fatalf("first-page cleanup left Alice's expired order or owner index")
	}

	if lo.GetOrder(bobUnexpiredID) == nil || lo.GetOrder(bobExpiredID) == nil || lo.GetOrder(aliceUnexpiredID) == nil {
		t.Fatalf("first-page cleanup removed an unexpired or unexamined order")
	}

	if lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, bobUnexpiredID)) == nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, aliceUnexpiredID)) == nil {
		t.Fatalf("first-page cleanup removed an unexpired owner index")
	}

	expired, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 10)
	if expired != 1 || cursor != 0 {
		t.Fatalf("second cleanup page = (%d, %d), want (1, 0)", expired, cursor)
	}

	if got := foo.BalanceOf(unitAlice) - aliceBefore; got != 300 {
		t.Fatalf("Alice refund after second page = %d, want 300", got)
	}

	if got := foo.BalanceOf(unitBob) - bobBefore; got != 700 {
		t.Fatalf("Bob refund after second page = %d, want 700", got)
	}

	if got := foo.BalanceOf(lo.Address()) - escrowBefore; got != 700 {
		t.Fatalf("proxy escrow after second page = %d, want 700 for remaining orders", got)
	}

	if lo.GetOrder(bobExpiredID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, bobExpiredID)) != nil {
		t.Fatalf("second-page cleanup left Bob's expired order or owner index")
	}

	if lo.GetOrder(bobUnexpiredID) == nil || lo.GetOrder(aliceUnexpiredID) == nil {
		t.Fatalf("cleanup removed an unexpired order")
	}

	if lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, bobUnexpiredID)) == nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, aliceUnexpiredID)) == nil {
		t.Fatalf("cleanup removed an unexpired owner index")
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	if refunded := lo.CancelOrder(cross(cur), aliceUnexpiredID); refunded != 200 {
		t.Fatalf("Alice's remaining order refund = %d, want 200", refunded)
	}

	testing.SetRealm(testing.NewUserRealm(unitBob))

	if refunded := lo.CancelOrder(cross(cur), bobUnexpiredID); refunded != 500 {
		t.Fatalf("Bob's remaining order refund = %d, want 500", refunded)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after test cleanup = %d, want %d", got, escrowBefore)
	}
}
