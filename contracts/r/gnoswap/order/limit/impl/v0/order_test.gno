package impl

import (
	"math"
	"strconv"
	"strings"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"

	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func TestCreateOrderRejectsInvalidTokenTermsWithoutChangingStore(cur realm, t *testing.T) {
	owner := testutils.TestAddress("limit-create-owner")
	tests := []struct {
		name          string
		tokenIn       string
		tokenOut      string
		expectedError string
	}{
		{name: "empty input token", tokenOut: "out", expectedError: errInvalidTokenIn},
		{name: "empty output token", tokenIn: "in", expectedError: errInvalidTokenOut},
		{name: "same token", tokenIn: "same", tokenOut: "same", expectedError: errSameToken},
		{name: "unregistered input token", tokenIn: "gno.land/r/gnoswap/order/limit/testing/missing.LIMITTEST", tokenOut: "out", expectedError: errInvalidTokenIn},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(owner))

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				createTestOrder(cross(cur), implementation, tt.tokenIn, tt.tokenOut, 10, 5, 0, time.Now().Unix()+3600)
			})

			if orderStore.GetNextOrderID() != 1 || orderStore.GetOrders().Get(plimit.OrderKey(1)) != nil || orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, 1)) != nil {
				t.Fatalf("rejected creation changed next ID or order indexes")
			}
		})
	}
}

func TestCreateOrderValidatesBaseTokenBeforeMutatingState(cur realm, t *testing.T) {
	unitPrepare(cur)
	unitFundAndApproveAdmission(cur, unitAlice)

	beforeBalances := unitReadAdmissionBalances(unitAlice)
	beforeOrders, beforeOwners := lo.GetOrders().Size(), lo.GetOrdersByOwner().Size()
	nextID := lo.GetNextOrderID()

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	for _, baseToken := range []string{"", "gno.land/r/onbloc/bar.NOT_BAR"} {
		uassert.AbortsContains(t, cur, errInvalidBaseToken, func() {
			lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 100, 50, 0, time.Now().Unix()+3600, baseToken)
		})
		unitAssertAdmissionBalancesUnchanged(t, beforeBalances, unitAlice)
		uassert.Equal(t, beforeOrders, lo.GetOrders().Size())
		uassert.Equal(t, beforeOwners, lo.GetOrdersByOwner().Size())
		uassert.Equal(t, nextID, lo.GetNextOrderID())
		uassert.True(t, lo.GetOrder(nextID) == nil)
		uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, nextID)))
	}
}

func TestCreateOrderAcceptsInputOrOutputBaseToken(cur realm, t *testing.T) {
	unitPrepare(cur)
	unitFundAndApproveAdmission(cur, unitAlice)
	testing.SetRealm(testing.NewUserRealm(unitAlice))

	for _, baseToken := range []string{unitFooPath, unitBarPath} {
		id := lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 100, 50, 0, time.Now().Unix()+3600, baseToken)
		order := lo.GetOrder(id)
		urequire.NotNil(t, order)
		uassert.Equal(t, unitFooPath, order.TokenIn())
		uassert.Equal(t, unitBarPath, order.TokenOut())
		uassert.Equal(t, int64(100), order.MakingAmount())
		uassert.Equal(t, int64(50), order.TakingAmount())
		uassert.Equal(t, int64(100), lo.CancelOrder(cross(cur), id))
	}
}

func TestLimitAdmissionDurationBoundaries(cur realm, t *testing.T) {
	unitPrepare(cur)

	minID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+300)
	minOrder := lo.GetOrder(minID)
	urequire.NotNil(t, minOrder)
	uassert.Equal(t, int64(300), minOrder.ExpiresAt()-minOrder.CreatedAt())

	maxID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+2_678_400)
	maxOrder := lo.GetOrder(maxID)
	urequire.NotNil(t, maxOrder)
	uassert.Equal(t, int64(2_678_400), maxOrder.ExpiresAt()-maxOrder.CreatedAt())
	uassert.Equal(t, minID+1, maxID)

	beforeBalances := unitReadAdmissionBalances(unitAlice)
	beforeOrders := lo.GetOrders().Size()
	beforeOwners := lo.GetOrdersByOwner().Size()

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.AbortsContains(t, cur, errDeadlineTooLong, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 100, 50, 0, time.Now().Unix()+2_678_401, unitFooPath)
	})
	unitAssertAdmissionBalancesUnchanged(t, beforeBalances, unitAlice)
	uassert.Equal(t, beforeOrders, lo.GetOrders().Size())
	uassert.Equal(t, beforeOwners, lo.GetOrdersByOwner().Size())

	nextID := maxID + 1
	uassert.True(t, lo.GetOrder(nextID) == nil)
	uassert.True(t, !lo.GetOrders().Has(plimit.OrderKey(nextID)))
	uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, nextID)))

	thirdID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+300)
	uassert.Equal(t, nextID, thirdID)
	uassert.True(t, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, thirdID)))
	testing.SetRealm(testing.NewUserRealm(unitAlice))

	for _, id := range []uint64{minID, maxID, thirdID} {
		uassert.Equal(t, int64(100), lo.CancelOrder(cross(cur), id))
	}
}

func TestLimitAdmissionRejectsInvalidOutputAndDomainTermsWithoutSideEffects(cur realm, t *testing.T) {
	unitPrepare(cur)

	tests := []struct {
		name          string
		tokenOut      string
		making        int64
		taking        int64
		slippage      int64
		expectedError string
	}{
		{
			name:          "unregistered output token",
			tokenOut:      "gno.land/r/gnoswap/order/limit/testing/missing_output.LIMITTEST",
			making:        100,
			taking:        50,
			expectedError: errInvalidTokenOut,
		},
		{
			name:          "negative making amount",
			tokenOut:      unitBarPath,
			making:        -1,
			taking:        50,
			expectedError: errInvalidMakingAmount,
		},
		{
			name:          "negative taking amount",
			tokenOut:      unitBarPath,
			making:        100,
			taking:        -1,
			expectedError: errInvalidTakingAmount,
		},
		{
			name:          "negative slippage",
			tokenOut:      unitBarPath,
			making:        100,
			taking:        50,
			slippage:      -1,
			expectedError: errInvalidSlippage,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			config := lo.GetConfig()
			defer unitRestoreConfig(cur, config)

			testing.SetRealm(testing.NewUserRealm(unitAdmin))

			lo.SetMinMakingAmount(cross(cur), 1)
			lo.SetOrderDeadlines(cross(cur), 1, 3_600)
			baselineID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+60)
			unitFundAndApproveAdmission(cur, unitAlice)

			beforeBalances := unitReadAdmissionBalances(unitAlice)
			beforeOrders := lo.GetOrders().Size()
			beforeOwners := lo.GetOrdersByOwner().Size()

			testing.SetRealm(testing.NewUserRealm(unitAlice))
			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				lo.CreateOrder(cross(cur), unitFooPath, tt.tokenOut, tt.making, tt.taking, tt.slippage, time.Now().Unix()+60, unitFooPath)
			})

			unitAssertAdmissionBalancesUnchanged(t, beforeBalances, unitAlice)
			uassert.Equal(t, beforeOrders, lo.GetOrders().Size())
			uassert.Equal(t, beforeOwners, lo.GetOrdersByOwner().Size())

			nextID := baselineID + 1
			uassert.True(t, lo.GetOrder(nextID) == nil)
			uassert.True(t, !lo.GetOrders().Has(plimit.OrderKey(nextID)))
			uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, nextID)))

			validID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+60)
			uassert.Equal(t, nextID, validID)
			uassert.True(t, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, validID)))
			testing.SetRealm(testing.NewUserRealm(unitAlice))
			uassert.Equal(t, int64(100), lo.CancelOrder(cross(cur), baselineID))
			uassert.Equal(t, int64(100), lo.CancelOrder(cross(cur), validID))
		})
	}
}

func TestLimitAdmissionRejectsExhaustedOrderIDBeforePull(cur realm, t *testing.T) {
	unitPrepare(cur)
	orderStore := newInitializedLimitOrderStore(cur)
	urequire.NoError(t, orderStore.SetNextOrderID(0, cur, math.MaxUint64))
	implementation := NewLimitOrderImpl(orderStore)

	unitFundAndApproveAdmission(cur, unitAlice)

	beforeBalances := unitReadAdmissionBalances(unitAlice)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.AbortsContains(t, cur, errAmountOverflow, func() {
		createTestOrder(cross(cur), implementation, unitFooPath, unitBarPath, 100, 50, 0, time.Now().Unix()+3600)
	})
	unitAssertAdmissionBalancesUnchanged(t, beforeBalances, unitAlice)
	uassert.Equal(t, uint64(math.MaxUint64), orderStore.GetNextOrderID())
	uassert.Equal(t, 0, orderStore.GetOrders().Size())
	uassert.Equal(t, 0, orderStore.GetOrdersByOwner().Size())
	uassert.True(t, !orderStore.GetOrders().Has(plimit.OrderKey(math.MaxUint64)))
	uassert.True(t, !orderStore.GetOrders().Has(plimit.OrderKey(0)))
	uassert.True(t, !orderStore.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, 0)))
	uassert.True(t, !orderStore.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, math.MaxUint64)))
}

func TestLimitMinMakingThresholdBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	unitPrepare(cur)

	config := lo.GetConfig()
	defer unitRestoreConfig(cur, config)

	initial := config.MinMakingAmount()

	for _, invalid := range []int64{0, -1} {
		testing.SetRealm(testing.NewUserRealm(unitAdmin))
		uassert.AbortsContains(t, cur, errInvalidConfig, func() {
			lo.SetMinMakingAmount(cross(cur), invalid)
		})
		uassert.Equal(t, initial, lo.GetConfig().MinMakingAmount())
	}

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetMinMakingAmount(cross(cur), initial+1)
	uassert.Equal(t, initial+1, lo.GetConfig().MinMakingAmount())
}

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

// The returned cursor names the last examined order even when cleanup removed it.
func TestCleanupExpiredOrdersResumesAfterRemovedCursorAndRefundsRemainder(cur realm, t *testing.T) {
	tests := []struct {
		name        string
		filledInput int64
		wantRefund  int64
	}{
		{name: "unfilled expired order", filledInput: 0, wantRefund: 1_000},
		{name: "partially filled expired order", filledInput: 400, wantRefund: 600},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			unitPrepare(cur)

			originalConfig := lo.GetConfig()
			defer unitRestoreConfig(cur, originalConfig)

			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetExecutionFeeRate(cross(cur), 0)
			lo.SetOrderDeadlines(cross(cur), 1, originalConfig.MaxOrderDuration())
			lo.SetMaxCleanupBatchSize(cross(cur), 1)

			expiresAt := time.Now().Unix() + 10
			aliceInputBefore := foo.BalanceOf(unitAlice)
			bobInputBefore := foo.BalanceOf(unitBob)
			escrowBefore := foo.BalanceOf(lo.Address())
			aliceOrderID := unitCreate(cur, unitAlice, 1_000, 1, expiresAt)
			bobOrderID := unitCreate(cur, unitBob, 500, 1, expiresAt)

			if tt.filledInput > 0 {
				actualInput, output := unitExecute(cur, aliceOrderID, tt.filledInput)
				uassert.Equal(t, tt.filledInput, actualInput)
				uassert.True(t, output > 0, "the order has a real partial fill before expiry")
			}

			testing.SkipHeights(3)

			if now := time.Now().Unix(); now <= expiresAt {
				testing.SkipHeights((expiresAt-now)/5 + 1)
			}

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("lim-cleanup-cursor")))

			expired, cursor := lo.CleanupExpiredOrders(cross(cur), aliceOrderID-1, 10)
			uassert.Equal(t, 1, expired)
			uassert.Equal(t, aliceOrderID, cursor)
			uassert.True(t, lo.GetOrder(aliceOrderID) == nil, "the first page removes the cursor order")
			uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, aliceOrderID)), "the first page removes the cursor owner index")
			uassert.Equal(t, tt.wantRefund, foo.BalanceOf(unitAlice)-aliceInputBefore)
			uassert.Equal(t, bobInputBefore, foo.BalanceOf(unitBob))
			uassert.Equal(t, int64(500), foo.BalanceOf(lo.Address())-escrowBefore)
			uassert.True(t, lo.GetOrder(bobOrderID) != nil, "the unexamined order stays escrowed")

			expired, cursor = lo.CleanupExpiredOrders(cross(cur), cursor, 10)
			uassert.Equal(t, 1, expired)
			uassert.Equal(t, uint64(0), cursor)
			uassert.True(t, lo.GetOrder(bobOrderID) == nil, "the removed cursor resumes at the next order")
			uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitBob, bobOrderID)), "the resumed page removes the owner index")
			uassert.Equal(t, int64(500), foo.BalanceOf(unitBob)-bobInputBefore)
			uassert.Equal(t, tt.wantRefund, foo.BalanceOf(unitAlice)-aliceInputBefore)
			uassert.Equal(t, escrowBefore, foo.BalanceOf(lo.Address()))
		})
	}
}

func TestCancelOrderRejectsInactiveOrInvalidStoredOrders(cur realm, t *testing.T) {
	owner := testutils.TestAddress("lim-cancel-st-owner")
	tests := []struct {
		name          string
		value         any
		expectedError string
	}{
		{name: "order without remaining input", value: newInactiveTestOrder(3, owner), expectedError: errOrderNotActive},
		{name: "non-order value", value: "invalid", expectedError: errInvalidState},
		{name: "nil order pointer", value: (*plimit.Order)(nil), expectedError: errInvalidState},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			orderStore.GetOrders().Set(plimit.OrderKey(3), tt.value)
			orderStore.GetOrdersByOwner().Set(plimit.OwnerOrderKey(owner, 3), uint64(3))
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(owner))
			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				cancelTestOrder(cross(cur), implementation, 3)
			})

			unitAssertStoredOrderValueUnchanged(t, orderStore, 3, tt.value)
			uassert.Equal(t, uint64(3), orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, 3)).(uint64))
		})
	}
}

func TestCreateOrderEscrowsAndSnapshotsFeeRate(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 37)

	makingAmount := int64(2_000)
	ownerBefore := foo.BalanceOf(unitAlice)
	escrowBefore := foo.BalanceOf(lo.Address())
	orderID := unitCreate(cur, unitAlice, makingAmount, 500, time.Now().Unix()+3600)

	order := lo.GetOrder(orderID)
	if order == nil {
		t.Fatalf("created order %d is missing", orderID)
	}

	if order.ID() != orderID || order.Owner() != unitAlice || order.TokenIn() != unitFooPath || order.TokenOut() != unitBarPath {
		t.Fatalf("created order identity/terms = (%d, %v, %s, %s), want (%d, %v, %s, %s)", order.ID(), order.Owner(), order.TokenIn(), order.TokenOut(), orderID, unitAlice, unitFooPath, unitBarPath)
	}

	if order.MakingAmount() != makingAmount || order.TakingAmount() != 500 || order.ExecutionFeeRate() != 37 {
		t.Fatalf("created order terms = (%d, %d, %d), want (%d, 500, 37)", order.MakingAmount(), order.TakingAmount(), order.ExecutionFeeRate(), makingAmount)
	}

	if got := foo.BalanceOf(unitAlice); got != ownerBefore {
		t.Fatalf("owner FOO balance after escrow = %d, want unchanged %d", got, ownerBefore)
	}

	if got := foo.BalanceOf(lo.Address()) - escrowBefore; got != makingAmount {
		t.Fatalf("proxy escrow increase = %d, want %d", got, makingAmount)
	}

	ownerIndexValue := lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID))

	indexedID, ok := ownerIndexValue.(uint64)
	if !ok || indexedID != orderID {
		t.Fatalf("owner index value = %v, want order ID %d", ownerIndexValue, orderID)
	}

	if value := lo.GetOrders().Get(plimit.OrderKey(orderID)); value == nil {
		t.Fatalf("public order index omitted order %d", orderID)
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	if refunded := lo.CancelOrder(cross(cur), orderID); refunded != makingAmount {
		t.Fatalf("cleanup cancellation refund = %d, want %d", refunded, makingAmount)
	}
}

func TestCreateOrderRejectedBoundariesPreservePublicState(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetMinMakingAmount(cross(cur), 200)

	baselineID := unitCreate(cur, unitAlice, 200, 100, time.Now().Unix()+3600)
	nextExpectedID := baselineID + 1

	// Ensure a wrongly reordered validation could transfer from a funded owner;
	// compare live balances and allowance after each caught abort rather than
	// relying on filetest panic recovery to roll state back.
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Transfer(cross(cur), unitAlice, 400)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	foo.Approve(cross(cur), lo.Address(), unitMaxApprove)

	ownerBefore := foo.BalanceOf(unitAlice)
	escrowBefore := foo.BalanceOf(lo.Address())
	allowanceBefore := foo.Allowance(unitAlice, lo.Address())
	validExpiry := time.Now().Unix() + 3600

	uassert.AbortsContains(t, cur, errInvalidMakingAmount, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 199, 100, 0, validExpiry, unitFooPath)
	})

	if got := foo.BalanceOf(unitAlice); got != ownerBefore {
		t.Fatalf("owner FOO balance after below-minimum abort = %d, want %d", got, ownerBefore)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after below-minimum abort = %d, want %d", got, escrowBefore)
	}

	if got := foo.Allowance(unitAlice, lo.Address()); got != allowanceBefore {
		t.Fatalf("proxy allowance after below-minimum abort = %d, want %d", got, allowanceBefore)
	}

	if lo.GetOrder(nextExpectedID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, nextExpectedID)) != nil {
		t.Fatalf("below-minimum abort left order/index at candidate ID %d", nextExpectedID)
	}

	tooSoonExpiry := time.Now().Unix() + originalConfig.MinOrderDuration() - 1

	uassert.AbortsContains(t, cur, errDeadlineTooShort, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 200, 100, 0, tooSoonExpiry, unitFooPath)
	})

	if got := foo.BalanceOf(unitAlice); got != ownerBefore {
		t.Fatalf("owner FOO balance after short-deadline abort = %d, want %d", got, ownerBefore)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after short-deadline abort = %d, want %d", got, escrowBefore)
	}

	if got := foo.Allowance(unitAlice, lo.Address()); got != allowanceBefore {
		t.Fatalf("proxy allowance after short-deadline abort = %d, want %d", got, allowanceBefore)
	}

	if lo.GetOrder(nextExpectedID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, nextExpectedID)) != nil {
		t.Fatalf("short-deadline abort left order/index at candidate ID %d", nextExpectedID)
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	createdAfterRejects := lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 200, 100, 0, time.Now().Unix()+3600, unitFooPath)
	if createdAfterRejects != nextExpectedID {
		t.Fatalf("next ID after rejected creations = %d, want %d", createdAfterRejects, nextExpectedID)
	}

	if refunded := lo.CancelOrder(cross(cur), baselineID); refunded != 200 {
		t.Fatalf("baseline order refund = %d, want 200", refunded)
	}

	if refunded := lo.CancelOrder(cross(cur), createdAfterRejects); refunded != 200 {
		t.Fatalf("post-rejection order refund = %d, want 200", refunded)
	}
}

func TestCancelOrderRefundsOnlyUnsoldInputAndIsolatesOwners(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 0)

	aliceBefore := foo.BalanceOf(unitAlice)
	bobBefore := foo.BalanceOf(unitBob)
	escrowBefore := foo.BalanceOf(lo.Address())
	aliceOrderID := unitCreate(cur, unitAlice, 1_000, 100, time.Now().Unix()+3600)
	bobOrderID := unitCreate(cur, unitBob, 500, 50, time.Now().Unix()+3600)

	actualInput, output := unitExecute(cur, aliceOrderID, 400)
	if actualInput != 400 || output <= 0 {
		t.Fatalf("partial fill = (%d, %d), want input 400 and positive output", actualInput, output)
	}

	if order := lo.GetOrder(aliceOrderID); order == nil || order.RemainingInput() != 600 {
		t.Fatalf("partially filled Alice order remaining input = %v, want 600", order)
	}

	aliceBeforeRejectedCalls := foo.BalanceOf(unitAlice)
	bobBeforeRejectedCalls := foo.BalanceOf(unitBob)
	escrowBeforeRejectedCalls := foo.BalanceOf(lo.Address())

	uassert.AbortsContains(t, cur, errNotOrderOwner, func() {
		testing.SetRealm(testing.NewUserRealm(unitBob))
		lo.CancelOrder(cross(cur), aliceOrderID)
	})
	uassert.AbortsContains(t, cur, errOrderNotFound, func() {
		testing.SetRealm(testing.NewUserRealm(unitAlice))
		lo.CancelOrder(cross(cur), bobOrderID+1)
	})

	if foo.BalanceOf(unitAlice) != aliceBeforeRejectedCalls || foo.BalanceOf(unitBob) != bobBeforeRejectedCalls || foo.BalanceOf(lo.Address()) != escrowBeforeRejectedCalls {
		t.Fatalf("rejected cancellation changed owner or proxy token balances")
	}

	if lo.GetOrder(aliceOrderID) == nil || lo.GetOrder(bobOrderID) == nil {
		t.Fatalf("rejected cancellation removed an existing order")
	}

	if lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, aliceOrderID)) == nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, bobOrderID)) == nil {
		t.Fatalf("rejected cancellation removed an existing owner index")
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	if refunded := lo.CancelOrder(cross(cur), aliceOrderID); refunded != 600 {
		t.Fatalf("Alice cancellation refund = %d, want unsold input 600", refunded)
	}

	if got := foo.BalanceOf(unitAlice) - aliceBefore; got != 600 {
		t.Fatalf("Alice FOO refund = %d, want 600", got)
	}

	if lo.GetOrder(aliceOrderID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, aliceOrderID)) != nil {
		t.Fatalf("Alice cancellation left her order or owner index")
	}

	if order := lo.GetOrder(bobOrderID); order == nil || order.RemainingInput() != 500 {
		t.Fatalf("Bob order after Alice cancellation = %v, want unchanged 500 input", order)
	}

	if got := lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, bobOrderID)); got != bobOrderID {
		t.Fatalf("Bob owner index value after Alice cancellation = %v, want %d", got, bobOrderID)
	}

	if got := foo.BalanceOf(lo.Address()) - escrowBefore; got != 500 {
		t.Fatalf("proxy escrow after Alice cancellation = %d, want Bob's 500", got)
	}

	testing.SetRealm(testing.NewUserRealm(unitBob))

	if refunded := lo.CancelOrder(cross(cur), bobOrderID); refunded != 500 {
		t.Fatalf("Bob cancellation refund = %d, want 500", refunded)
	}

	if got := foo.BalanceOf(unitBob) - bobBefore; got != 500 {
		t.Fatalf("Bob FOO refund = %d, want 500", got)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after both cancellations = %d, want %d", got, escrowBefore)
	}
}

func TestCancelExpiredOrderStillRefundsOwner(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetOrderDeadlines(cross(cur), 1, originalConfig.MaxOrderDuration())

	makingAmount := int64(600)
	ownerBefore := foo.BalanceOf(unitAlice)
	escrowBefore := foo.BalanceOf(lo.Address())
	expiresAt := time.Now().Unix() + 10
	orderID := unitCreate(cur, unitAlice, makingAmount, 100, expiresAt)

	testing.SkipHeights(3)

	if now := time.Now().Unix(); now < expiresAt {
		testing.SkipHeights((expiresAt-now)/5 + 1)
	}

	order := lo.GetOrder(orderID)
	if order == nil || order.Status(time.Now().Unix()) != plimit.OrderStatusExpired {
		t.Fatalf("order %d did not remain pending in expired state before cancellation", orderID)
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	if refunded := lo.CancelOrder(cross(cur), orderID); refunded != makingAmount {
		t.Fatalf("expired order refund = %d, want %d", refunded, makingAmount)
	}

	if got := foo.BalanceOf(unitAlice) - ownerBefore; got != makingAmount {
		t.Fatalf("owner FOO refund after expiry = %d, want %d", got, makingAmount)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after expired cancellation = %d, want %d", got, escrowBefore)
	}

	if lo.GetOrder(orderID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) != nil {
		t.Fatalf("expired cancellation left order %d or its owner index", orderID)
	}
}

func TestLimitExactExpiryStopsFillsButAllowsRefunds(cur realm, t *testing.T) {
	unitPrepare(cur)

	config := lo.GetConfig()
	defer unitRestoreConfig(cur, config)

	lo.SetExecutionFeeRate(cross(cur), 0)
	lo.SetOrderDeadlines(cross(cur), 1, 3600)

	expiresAt := time.Now().Unix() + 10
	alice := unitCreate(cur, unitAlice, 1000, 100, expiresAt)
	bob := unitCreate(cur, unitBob, 300, 100, expiresAt)

	testing.SkipHeights(1)
	uassert.Equal(t, expiresAt-5, time.Now().Unix())

	_, output := unitExecute(cur, alice, 400)
	ownerOutput := bar.BalanceOf(unitAlice)

	uassert.True(t, output >= 40)

	testing.SkipHeights(1)
	uassert.Equal(t, expiresAt, time.Now().Unix())

	before := unitReadSettlement(alice, unitAlice)
	uassert.True(t, before.order.Status(time.Now().Unix()) == plimit.OrderStatusExpired)
	testing.SetRealm(testing.NewUserRealm(unitKeeper))
	uassert.AbortsContains(t, cur, errOrderExpired, func() {
		lo.ExecuteOrder(cross(cur), alice, 600, 500, "0")
	})
	unitAssertSettlementUnchanged(t, before, alice, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(600), lo.CancelOrder(cross(cur), alice))
	uassert.Equal(t, before.ownerInput+600, foo.BalanceOf(unitAlice))
	uassert.Equal(t, ownerOutput, bar.BalanceOf(unitAlice))
	uassert.True(t, lo.GetOrder(alice) == nil)
	uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, alice)))

	bobBefore := foo.BalanceOf(unitBob)
	aliceBefore := foo.BalanceOf(unitAlice)
	expired, _ := lo.CleanupExpiredOrders(cross(cur), alice, 1)
	uassert.Equal(t, 1, expired)
	uassert.Equal(t, bobBefore+300, foo.BalanceOf(unitBob))
	uassert.Equal(t, aliceBefore, foo.BalanceOf(unitAlice))
	uassert.True(t, lo.GetOrder(bob) == nil)
	uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitBob, bob)))
	uassert.Equal(t, before.escrowInput-900, foo.BalanceOf(lo.Address()))
}

func TestLimitAdmissionPolicyUpdatesLeaveExistingOrdersExecutable(cur realm, t *testing.T) {
	unitPrepare(cur)

	config := lo.GetConfig()
	defer unitRestoreConfig(cur, config)

	lo.SetExecutionFeeRate(cross(cur), 0)
	lo.SetMinMakingAmount(cross(cur), 100)
	lo.SetOrderDeadlines(cross(cur), 10, 1000)

	expiresAt := time.Now().Unix() + 100
	alice := unitCreate(cur, unitAlice, 1000, 100, expiresAt)
	bob := unitCreate(cur, unitBob, 1000, 100, expiresAt)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetMinMakingAmount(cross(cur), 2000)
	lo.SetOrderDeadlines(cross(cur), 200, 500)

	before := unitReadSettlement(alice, unitAlice)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.AbortsContains(t, cur, errInvalidMakingAmount, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 1000, 100, 0, time.Now().Unix()+300, unitFooPath)
	})
	uassert.AbortsContains(t, cur, errDeadlineTooShort, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 2000, 100, 0, expiresAt, unitFooPath)
	})
	unitAssertSettlementUnchanged(t, before, alice, unitAlice)
	uassert.Equal(t, expiresAt, lo.GetOrder(alice).ExpiresAt())
	input, output := unitExecute(cur, alice, 400)
	uassert.Equal(t, int64(400), input)
	uassert.Equal(t, before.ownerOutput+output, bar.BalanceOf(unitAlice))
	uassert.Equal(t, int64(600), lo.GetOrder(alice).RemainingInput())
	uassert.Equal(t, expiresAt, lo.GetOrder(alice).ExpiresAt())
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(600), lo.CancelOrder(cross(cur), alice))
	uassert.Equal(t, before.ownerInput+600, foo.BalanceOf(unitAlice))
	bobBefore := foo.BalanceOf(unitBob)
	testing.SetRealm(testing.NewUserRealm(unitBob))
	uassert.Equal(t, int64(1000), lo.CancelOrder(cross(cur), bob))
	uassert.Equal(t, bobBefore+1000, foo.BalanceOf(unitBob))
	uassert.Equal(t, before.escrowInput-2000, foo.BalanceOf(lo.Address()))
	uassert.True(t, lo.GetOrder(alice) == nil && lo.GetOrder(bob) == nil)
}

func TestHaltTransitionWithdrawsFundedOrdersAfterResume(cur realm, t *testing.T) {
	for _, target := range []string{halt.TargetLimit, halt.TargetAll} {
		t.Run(target, func(cur realm, t *testing.T) {
			t.Run("cancel partially filled order", func(cur realm, t *testing.T) {
				unitPrepare(cur)

				previousConfig := lo.GetConfig()
				defer unitRestoreConfig(cur, previousConfig)

				previousHalts := unitHaltTransitionClearSwitches(cur)
				defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

				previousProtocolFeeHalt := feeSettlementIsProtocolFeeHalted()
				defer feeSettlementSetProtocolFeeHalt(cur, previousProtocolFeeHalt)

				feeSettlementSetProtocolFeeHalt(cur, false)

				testing.SetRealm(testing.NewUserRealm(unitAdmin))
				lo.SetExecutionFeeRate(cross(cur), 0)
				orderID := unitCreate(cur, unitAlice, 600, 1, time.Now().Unix()+3600)
				actualInput, output := unitExecute(cur, orderID, 200)
				uassert.Equal(t, int64(200), actualInput)
				uassert.True(t, output > 0, "the order has a real partial fill before cancellation")

				order := lo.GetOrder(orderID)
				uassert.True(t, order != nil, "the partially filled order remains active")
				remainingBeforeReject := order.RemainingInput()
				uassert.Equal(t, int64(400), remainingBeforeReject)

				beforeReject := unitReadSettlement(orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, true)
				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.AbortsContains(t, cur, errHalted, func() {
					lo.CancelOrder(cross(cur), orderID)
				})
				unitAssertSettlementUnchanged(t, beforeReject, orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, false)

				ownerInputBeforeRefund := foo.BalanceOf(unitAlice)
				proxyInputBeforeRefund := foo.BalanceOf(lo.Address())

				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.Equal(t, remainingBeforeReject, lo.CancelOrder(cross(cur), orderID))
				uassert.Equal(t, remainingBeforeReject, foo.BalanceOf(unitAlice)-ownerInputBeforeRefund)
				uassert.Equal(t, -remainingBeforeReject, foo.BalanceOf(lo.Address())-proxyInputBeforeRefund)
				uassert.True(t, lo.GetOrder(orderID) == nil, "resumed cancellation removes the order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "resumed cancellation removes the owner index")
			})

			t.Run("expired cleanup refunds after resume", func(cur realm, t *testing.T) {
				unitPrepare(cur)

				previousConfig := lo.GetConfig()
				defer unitRestoreConfig(cur, previousConfig)

				previousHalts := unitHaltTransitionClearSwitches(cur)
				defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

				testing.SetRealm(testing.NewUserRealm(unitAdmin))
				lo.SetOrderDeadlines(cross(cur), 1, previousConfig.MaxOrderDuration())
				lo.SetMaxCleanupBatchSize(cross(cur), 1)

				making := int64(700)
				expiresAt := time.Now().Unix() + 10
				ownerInputBeforeCreate := foo.BalanceOf(unitAlice)
				proxyInputBeforeCreate := foo.BalanceOf(lo.Address())
				orderID := unitCreate(cur, unitAlice, making, 1, expiresAt)

				testing.SkipHeights(3)

				if now := time.Now().Unix(); now <= expiresAt {
					testing.SkipHeights((expiresAt-now)/5 + 1)
				}

				order := lo.GetOrder(orderID)
				uassert.True(t, order != nil, "the expired order remains funded until cleanup")
				uassert.True(t, order.Status(time.Now().Unix()) == plimit.OrderStatusExpired, "the order has reached its expiry")
				uassert.Equal(t, int64(0), order.FilledInput())

				beforeReject := unitReadSettlement(orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, true)
				testing.SetRealm(testing.NewUserRealm(unitBob))
				uassert.AbortsContains(t, cur, errHalted, func() {
					lo.CleanupExpiredOrders(cross(cur), orderID-1, 1)
				})
				unitAssertSettlementUnchanged(t, beforeReject, orderID, unitAlice)

				unitSetOrderHalt(cur, target, halt.OperationWithdraw, false)
				testing.SetRealm(testing.NewUserRealm(unitBob))

				expired, cursor := lo.CleanupExpiredOrders(cross(cur), orderID-1, 1)
				uassert.Equal(t, 1, expired)
				uassert.Equal(t, uint64(0), cursor)
				uassert.Equal(t, making, foo.BalanceOf(unitAlice)-ownerInputBeforeCreate)
				uassert.Equal(t, proxyInputBeforeCreate, foo.BalanceOf(lo.Address()))
				uassert.True(t, lo.GetOrder(orderID) == nil, "resumed cleanup removes the expired order")
				uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "resumed cleanup removes the owner index")
			})
		})
	}
}

func TestCleanupExpiredOrdersByIDsValidatesBoundedCanonicalCSV(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousHalts := unitHaltTransitionClearSwitches(cur)
	defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetMaxCleanupBatchSize(cross(cur), 2)

	orderID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+3600)
	before := unitReadSettlement(orderID, unitAlice)
	invalid := []string{
		"0",
		"01",
		"+1",
		"-1",
		"1,",
		"1,,2",
		"1,1",
		"2,1",
		"18446744073709551616",
		strings.Repeat("1", maxCleanupOrderIDsCSVLength+1),
		"1,2,3",
	}

	testing.SetRealm(testing.NewUserRealm(unitBob))

	for _, orderIDs := range invalid {
		uassert.AbortsContains(t, cur, errInvalidCleanupOrderIDs, func() {
			lo.CleanupExpiredOrdersByIDs(cross(cur), orderIDs)
		})
		unitAssertSettlementUnchanged(t, before, orderID, unitAlice)
	}

	expired, retryOrderIDs := lo.CleanupExpiredOrdersByIDs(
		cross(cur),
		"18446744073709551614,18446744073709551615",
	)
	uassert.Equal(t, 0, expired)
	uassert.Equal(t, "", retryOrderIDs)

	orderIDCSV := strconv.FormatUint(orderID, 10)
	expired, retryOrderIDs = lo.CleanupExpiredOrdersByIDs(
		cross(cur),
		orderIDCSV+",18446744073709551615",
	)
	uassert.Equal(t, 0, expired)
	uassert.Equal(t, orderIDCSV, retryOrderIDs)
	unitAssertSettlementUnchanged(t, before, orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	lo.CancelOrder(cross(cur), orderID)
}

func TestCleanupExpiredOrdersByIDsRefundsOnlyNamedExpiredRemainder(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousHalts := unitHaltTransitionClearSwitches(cur)
	defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetOrderDeadlines(cross(cur), 1, previousConfig.MaxOrderDuration())

	expiry := time.Now().Unix() + 30
	partialID := unitCreate(cur, unitAlice, 1_000, 500, expiry)
	unitExecute(cur, partialID, 400)

	missingID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+3600)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	lo.CancelOrder(cross(cur), missingID)

	activeID := unitCreate(cur, unitBob, 200, 100, time.Now().Unix()+3600)
	active2ID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+3600)
	unrequestedExpiredID := unitCreate(cur, unitAlice, 200, 100, expiry)

	if now := time.Now().Unix(); now <= expiry {
		testing.SkipHeights((expiry-now)/5 + 1)
	}

	cleaner := testutils.TestAddress("cleanup-ids-cleaner")
	ownerBefore := foo.BalanceOf(unitAlice)
	escrowBefore := foo.BalanceOf(lo.Address())
	cleanerBefore := foo.BalanceOf(cleaner)

	testing.SetRealm(testing.NewUserRealm(cleaner))

	expired, retryOrderIDs := lo.CleanupExpiredOrdersByIDs(
		cross(cur),
		strconv.FormatUint(partialID, 10)+","+strconv.FormatUint(missingID, 10)+","+strconv.FormatUint(activeID, 10)+","+strconv.FormatUint(active2ID, 10),
	)
	uassert.Equal(t, 1, expired)
	uassert.Equal(t, strconv.FormatUint(activeID, 10)+","+strconv.FormatUint(active2ID, 10), retryOrderIDs)
	uassert.Equal(t, int64(600), foo.BalanceOf(unitAlice)-ownerBefore)
	uassert.Equal(t, int64(-600), foo.BalanceOf(lo.Address())-escrowBefore)
	uassert.Equal(t, cleanerBefore, foo.BalanceOf(cleaner))
	uassert.True(t, lo.GetOrder(partialID) == nil, "the named expired order was removed")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, partialID)) == nil, "the refunded order's owner index was removed")
	uassert.True(t, lo.GetOrder(missingID) == nil, "the already-settled ID was skipped")
	uassert.True(t, lo.GetOrder(activeID) != nil, "the first active order was retained for retry")
	uassert.True(t, lo.GetOrder(active2ID) != nil, "the second active order was retained for retry")
	uassert.True(t, lo.GetOrder(unrequestedExpiredID) != nil, "an expired order outside the request was not scanned")

	expired, retryOrderIDs = lo.CleanupExpiredOrdersByIDs(cross(cur), strconv.FormatUint(unrequestedExpiredID, 10))
	uassert.Equal(t, 1, expired)
	uassert.Equal(t, "", retryOrderIDs)

	testing.SetRealm(testing.NewUserRealm(unitBob))
	lo.CancelOrder(cross(cur), activeID)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	lo.CancelOrder(cross(cur), active2ID)
}

func TestCleanupExpiredOrdersByIDsRetriesInsufficientBalance(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, previousConfig)

	previousHalts := unitHaltTransitionClearSwitches(cur)
	defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetOrderDeadlines(cross(cur), 1, previousConfig.MaxOrderDuration())

	escrowBefore := foo.BalanceOf(lo.Address())
	expiry := time.Now().Unix() + 10
	largeID := unitCreate(cur, unitAlice, 200, 100, expiry)
	smallID := unitCreate(cur, unitAlice, 100, 50, expiry)

	if now := time.Now().Unix(); now <= expiry {
		testing.SkipHeights((expiry-now)/5 + 1)
	}

	ownerBefore := foo.BalanceOf(unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Burn(cross(cur), lo.Address(), escrowBefore+200)

	testing.SetRealm(testing.NewUserRealm(unitBob))

	expired, retryOrderIDs := lo.CleanupExpiredOrdersByIDs(
		cross(cur),
		strconv.FormatUint(largeID, 10)+","+strconv.FormatUint(smallID, 10),
	)
	uassert.Equal(t, 1, expired)
	uassert.Equal(t, strconv.FormatUint(largeID, 10), retryOrderIDs)
	uassert.Equal(t, int64(100), foo.BalanceOf(unitAlice)-ownerBefore)
	uassert.True(t, lo.GetOrder(largeID) != nil, "the underfunded order was retained")
	uassert.True(t, lo.GetOrder(smallID) == nil, "the funded order was refunded")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, largeID)) != nil, "the underfunded owner index was retained")

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Mint(cross(cur), lo.Address(), escrowBefore+200)
	testing.SetRealm(testing.NewUserRealm(unitBob))

	expired, retryOrderIDs = lo.CleanupExpiredOrdersByIDs(cross(cur), strconv.FormatUint(largeID, 10))
	uassert.Equal(t, 1, expired)
	uassert.Equal(t, "", retryOrderIDs)
	uassert.Equal(t, int64(300), foo.BalanceOf(unitAlice)-ownerBefore)
	uassert.Equal(t, escrowBefore, foo.BalanceOf(lo.Address()))
	uassert.True(t, lo.GetOrder(largeID) == nil, "the restored escrow allowed the retry")
}

func TestCleanupExpiredOrdersByIDsEmptyBatchAndWithdrawalHalt(cur realm, t *testing.T) {
	unitPrepare(cur)

	previousHalts := unitHaltTransitionClearSwitches(cur)
	defer unitHaltTransitionRestoreSwitches(cur, previousHalts)

	orderID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+3600)
	before := unitReadSettlement(orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitBob))

	expired, retryOrderIDs := lo.CleanupExpiredOrdersByIDs(cross(cur), "")
	uassert.Equal(t, 0, expired)
	uassert.Equal(t, "", retryOrderIDs)

	unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationWithdraw, true)
	uassert.AbortsContains(t, cur, errHalted, func() {
		lo.CleanupExpiredOrdersByIDs(cross(cur), "")
	})
	uassert.AbortsContains(t, cur, errHalted, func() {
		lo.CleanupExpiredOrdersByIDs(cross(cur), "not-a-csv")
	})
	unitAssertSettlementUnchanged(t, before, orderID, unitAlice)

	unitSetOrderHalt(cur, halt.TargetLimit, halt.OperationWithdraw, false)
	expired, retryOrderIDs = lo.CleanupExpiredOrdersByIDs(cross(cur), "")
	uassert.Equal(t, 0, expired)
	uassert.Equal(t, "", retryOrderIDs)
	unitAssertSettlementUnchanged(t, before, orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	lo.CancelOrder(cross(cur), orderID)
}
