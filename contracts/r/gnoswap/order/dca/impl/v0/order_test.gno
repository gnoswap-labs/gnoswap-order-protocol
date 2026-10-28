package impl

import (
	"math"
	"testing"
	"time"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func TestCreateOrderRejectsInvalidInput(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name               string
		inputToken         string
		outputToken        string
		interval           int64
		slotOffset         int64
		amountPerExecution int64
		executionCount     int64
		expectedError      string
	}{
		{name: "same token", inputToken: testFooPath, outputToken: testFooPath, interval: intervalMinute, amountPerExecution: 1000, executionCount: 1, expectedError: errInvalidToken},
		{name: "no pool", inputToken: testFooPath, outputToken: testBazPath, interval: intervalMinute, amountPerExecution: 1000, executionCount: 1, expectedError: errInvalidPool},
		{name: "interval not allowed", inputToken: testFooPath, outputToken: testBarPath, interval: 120, amountPerExecution: 1000, executionCount: 1, expectedError: errInvalidInterval},
		{name: "slot not allowed", inputToken: testFooPath, outputToken: testBarPath, interval: intervalMinute, slotOffset: 30, amountPerExecution: 1000, executionCount: 1, expectedError: errInvalidSlotOffset},
		{name: "daily slot off the hour", inputToken: testFooPath, outputToken: testBarPath, interval: intervalDay, slotOffset: 90 * intervalMinute, amountPerExecution: 1000, executionCount: 1, expectedError: errInvalidSlotOffset},
		{name: "zero amount", inputToken: testFooPath, outputToken: testBarPath, interval: intervalMinute, amountPerExecution: 0, executionCount: 1, expectedError: errInvalidAmount},
		{name: "negative amount", inputToken: testFooPath, outputToken: testBarPath, interval: intervalMinute, amountPerExecution: -5, executionCount: 1, expectedError: errInvalidAmount},
		{name: "zero rounds", inputToken: testFooPath, outputToken: testBarPath, interval: intervalMinute, amountPerExecution: 1000, executionCount: 0, expectedError: errInvalidExecutionCount},
		{name: "too many rounds", inputToken: testFooPath, outputToken: testBarPath, interval: intervalMinute, amountPerExecution: 1000, executionCount: defaultMaxExecutionCount + 1, expectedError: errInvalidExecutionCount},
		{name: "deposit overflows int64", inputToken: testFooPath, outputToken: testBarPath, interval: intervalMinute, amountPerExecution: math.MaxInt64/2 + 1, executionCount: 2, expectedError: "int64 multiplication overflow"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			fund(cur, testAliceAddr, 10_000)

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) {
					d.CreateOrder(0, rlm, tt.inputToken, tt.outputToken, tt.interval, tt.slotOffset, tt.amountPerExecution, tt.executionCount)
				})
			})
			uassert.Equal(t, 0, d.store.GetOrders().Size())
			uassert.Equal(t, 0, d.store.GetGroups().Size())
		})
	}
}

func TestCreateOrderNewGroup(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)

	escrowBefore := foo.BalanceOf(testImplAddr)
	ownerBefore := foo.BalanceOf(testAliceAddr)
	orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 3)
	now := time.Now().Unix()

	order := mustOrder(d, orderID)
	group := mustGroup(d, testGroupID)
	roundMark := group.GetRoundMark(order.EndRound())

	tests := []struct {
		name     string
		actual   any
		expected any
	}{
		{name: "first order id", actual: orderID, expected: uint64(1)},
		{name: "next order id", actual: d.store.GetNextOrderID(), expected: uint64(2)},
		{name: "owner", actual: order.Owner(), expected: testAliceAddr},
		{name: "joins at round 0", actual: order.StartRound(), expected: uint64(0)},
		{name: "ends after its rounds", actual: order.EndRound(), expected: uint64(3)},
		{name: "one log covers the three rounds", actual: order.ExecutionLogCount(), expected: int64(1)},
		{name: "logs stored", actual: d.store.GetExecutionLogs().Size(), expected: 1},
		{name: "group order amount", actual: group.OrderAmount(), expected: int64(1000)},
		{name: "active order count", actual: group.ActiveOrderCount(), expected: int64(1)},
		{name: "first round waits for the slot", actual: group.NextExecutionTimestamp() >= now, expected: true},
		{name: "slot is a minute boundary", actual: group.NextExecutionTimestamp() % intervalMinute, expected: int64(0)},
		{name: "first slot within one interval", actual: group.NextExecutionTimestamp()-now < intervalMinute, expected: true},
		{name: "scheduled", actual: d.store.GetScheduledGroups().Size(), expected: 1},
		{name: "end-round mark amount", actual: roundMark.OrderAmount(), expected: int64(1000)},
		{name: "end-round mark count", actual: roundMark.OrderCount(), expected: int64(1)},
		{name: "owner index", actual: d.store.GetOrdersByOwner().Has(pdca.OwnerOrderKey(testAliceAddr, orderID)), expected: true},
		{name: "group index", actual: d.store.GetOrdersByGroup().Has(pdca.GroupOrderKey(testGroupID, orderID)), expected: true},
		{name: "deposit escrowed", actual: foo.BalanceOf(testImplAddr) - escrowBefore, expected: int64(3000)},
		{name: "owner pays the funded deposit", actual: foo.BalanceOf(testAliceAddr), expected: ownerBefore},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual)
		})
	}
}

func TestCreateOrderJoinsGroup(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name               string
		setup              func(cur realm, d *dcaOrderImpl)
		executionCount     int64
		expectedOrderAmt   int64
		expectedActive     int64
		expectedStartRound uint64
		expectedMarkCount  int64
		keepsSchedule      bool
	}{
		{
			name:               "active group keeps its schedule",
			setup:              func(cur realm, d *dcaOrderImpl) { createFundedOrder(cur, d, testAliceAddr, 1000, 2) },
			executionCount:     2,
			expectedOrderAmt:   1500,
			expectedActive:     2,
			expectedStartRound: 0,
			expectedMarkCount:  2, // shares the end-round mark
			keepsSchedule:      true,
		},
		{
			name:               "different end round gets its own mark",
			setup:              func(cur realm, d *dcaOrderImpl) { createFundedOrder(cur, d, testAliceAddr, 1000, 2) },
			executionCount:     3,
			expectedOrderAmt:   1500,
			expectedActive:     2,
			expectedStartRound: 0,
			expectedMarkCount:  1,
			keepsSchedule:      true,
		},
		{
			name: "joins after executed rounds",
			setup: func(cur realm, d *dcaOrderImpl) {
				createFundedOrder(cur, d, testAliceAddr, 1000, 3)
				executeDue(cur, d, testGroupID)
			},
			executionCount:     1,
			expectedOrderAmt:   1500,
			expectedActive:     2,
			expectedStartRound: 1,
			expectedMarkCount:  1,
			keepsSchedule:      true,
		},
		{
			name: "idle group restarts at the next slot",
			setup: func(cur realm, d *dcaOrderImpl) {
				createFundedOrder(cur, d, testAliceAddr, 1000, 1)
				executeDue(cur, d, testGroupID)
				testing.SkipHeights(5 * intervalMinute / 5) // the stale slot passes
			},
			executionCount:     1,
			expectedOrderAmt:   500,
			expectedActive:     2, // the finished order is not claimed yet
			expectedStartRound: 1,
			expectedMarkCount:  1,
			keepsSchedule:      false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			tt.setup(cur, d)
			scheduledBefore := mustGroup(d, testGroupID).NextExecutionTimestamp()

			orderID := createFundedOrder(cur, d, testBobAddr, 500, tt.executionCount)
			order := mustOrder(d, orderID)
			group := mustGroup(d, testGroupID)

			uassert.Equal(t, 1, d.store.GetGroups().Size())
			uassert.Equal(t, tt.expectedOrderAmt, group.OrderAmount())
			uassert.Equal(t, tt.expectedActive, group.ActiveOrderCount())
			uassert.Equal(t, tt.expectedStartRound, order.StartRound())
			uassert.Equal(t, tt.expectedMarkCount, group.GetRoundMark(order.EndRound()).OrderCount())

			if tt.keepsSchedule {
				uassert.Equal(t, scheduledBefore, group.NextExecutionTimestamp())
			} else {
				uassert.True(t, group.NextExecutionTimestamp() > scheduledBefore, "an idle group must not run at a stale slot")
				uassert.True(t, group.NextExecutionTimestamp() >= time.Now().Unix())
			}
		})
	}
}

func TestCreateOrderOverflowsGroupAmounts(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name           string
		mutate         func(group *pdca.Group)
		executionCount int64
	}{
		{
			name:           "group order amount",
			mutate:         func(group *pdca.Group) { group.SetOrderAmount(math.MaxInt64) },
			executionCount: 2, // a new end-round mark, so only the group amount overflows
		},
		{
			name:           "end-round mark amount",
			mutate:         func(group *pdca.Group) { group.GetRoundMark(1).SetOrderAmount(math.MaxInt64) },
			executionCount: 1, // shares the end-round mark
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			createFundedOrder(cur, d, testAliceAddr, 1000, 1)
			tt.mutate(mustGroup(d, testGroupID))
			fund(cur, testBobAddr, 1000)

			uassert.AbortsContains(t, cur, "int64 addition overflow", func() {
				callAs(cur, testBobAddr, func(_ int, rlm realm) {
					d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1, tt.executionCount)
				})
			})
		})
	}
}

func TestCreateOrderInvalidFirstSlot(cur realm, t *testing.T) {
	tests := []struct {
		name       string
		interval   int64
		slotOffset int64
	}{
		{name: "offset of a full interval", interval: intervalMinute, slotOffset: intervalMinute},
		{name: "negative offset", interval: intervalMinute, slotOffset: -1},
		{name: "zero interval", interval: 0, slotOffset: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			_, _, _, _, err := d.createOrder(0, cur, testAliceAddr, testFooPath, testBarPath, tt.interval, tt.slotOffset, 1, 1)

			uassert.ErrorContains(t, err, errInvalidSlotOffset)
			uassert.Equal(t, 0, d.store.GetGroups().Size())
		})
	}
}

func TestCreateOrderEndRoundOverflow(cur realm, t *testing.T) {
	tests := []struct {
		name           string
		groupRound     uint64
		executionCount int64
	}{
		{name: "end round past the uint64 limit", groupRound: math.MaxUint64 - 1, executionCount: 2},
		{name: "group at the uint64 limit", groupRound: math.MaxUint64, executionCount: 1},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			groupID := pdca.MakeGroupID(testFooPath, testBarPath, intervalMinute, 0)
			group := pdca.NewGroup(groupID, testFooPath, testBarPath, intervalMinute, 0, 0)
			group.SetRound(tt.groupRound)
			d.store.GetGroups().Set(groupID, group)

			_, _, _, _, err := d.createOrder(0, cur, testAliceAddr, testFooPath, testBarPath, intervalMinute, 0, 1, tt.executionCount)

			uassert.ErrorContains(t, err, errInvalidExecutionCount)
			uassert.ErrorContains(t, err, pdca.ErrOverflow.Error())
			uassert.Equal(t, 0, d.store.GetOrders().Size())
			uassert.Equal(t, 0, d.store.GetExecutionLogs().Size())
		})
	}
}

func TestCreateOrderStoreFailure(cur realm, t *testing.T) {
	s := &failingStore{mockDCAOrderStore: newMockDCAOrderStore()}
	if err := initStoreData(0, cur, s); err != nil {
		panic(err)
	}

	s.failOn = "nextOrderID"
	d := NewDCAOrderImpl(s).(*dcaOrderImpl)

	_, _, _, _, err := d.createOrder(0, cur, testAliceAddr, testFooPath, testBarPath, intervalMinute, 0, 1, 1)

	uassert.ErrorIs(t, err, errStoreWrite)
	uassert.Equal(t, 0, d.store.GetOrders().Size())
}

func TestCancelOrder(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name            string
		executedRounds  int
		expectedRefund  int64
		expectClaimed   bool
		expectRemaining int64 // group order amount after the cancel
	}{
		{name: "before any round", executedRounds: 0, expectedRefund: 3000, expectClaimed: false, expectRemaining: 0},
		{name: "after one round", executedRounds: 1, expectedRefund: 2000, expectClaimed: true, expectRemaining: 0},
		{name: "after every round completes instead", executedRounds: 3, expectedRefund: 0, expectClaimed: true, expectRemaining: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 3)

			for i := 0; i < tt.executedRounds; i++ {
				executeDue(cur, d, testGroupID)
			}

			expectedClaimed := d.GetClaimableAmount(orderID)
			fooBefore, barBefore := foo.BalanceOf(testAliceAddr), bar.BalanceOf(testAliceAddr)

			refunded, claimed := int64(0), int64(0)

			callAs(cur, testAliceAddr, func(_ int, rlm realm) { refunded, claimed = d.CancelOrder(0, rlm, orderID) })

			group := mustGroup(d, testGroupID)

			uassert.Equal(t, tt.expectedRefund, refunded)
			uassert.Equal(t, expectedClaimed, claimed)
			uassert.Equal(t, tt.expectClaimed, claimed > 0)
			uassert.Equal(t, tt.expectedRefund, foo.BalanceOf(testAliceAddr)-fooBefore)
			uassert.Equal(t, claimed, bar.BalanceOf(testAliceAddr)-barBefore)
			uassert.Equal(t, tt.expectRemaining, group.OrderAmount())
			uassert.Equal(t, int64(0), group.ActiveOrderCount())
			uassert.Equal(t, 0, group.RoundMarkCount())
			uassert.Equal(t, 0, d.store.GetOrders().Size())
			uassert.Equal(t, 0, d.store.GetOrdersByOwner().Size())
			uassert.Equal(t, 0, d.store.GetOrdersByGroup().Size())
			uassert.Equal(t, 0, d.store.GetExecutionLogs().Size())
			uassert.Equal(t, 0, d.store.GetScheduledGroups().Size())
		})
	}
}

func TestCancelOrderKeepsOtherOrders(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)
	aliceID := createFundedOrder(cur, d, testAliceAddr, 1000, 2)
	bobID := createFundedOrder(cur, d, testBobAddr, 500, 2)

	callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.CancelOrder(0, rlm, aliceID) })

	group := mustGroup(d, testGroupID)
	uassert.Equal(t, int64(500), group.OrderAmount())
	uassert.Equal(t, int64(1), group.ActiveOrderCount())
	uassert.Equal(t, int64(500), group.GetRoundMark(2).OrderAmount())
	uassert.Equal(t, int64(1), group.GetRoundMark(2).OrderCount())
	uassert.Equal(t, int64(1), mustOrder(d, bobID).ExecutionLogCount())
	uassert.Equal(t, 1, d.store.GetExecutionLogs().Size()) // only bob's log is left
	uassert.Equal(t, 1, d.store.GetScheduledGroups().Size())
}

func TestCancelOrderFails(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		caller        address
		orderID       uint64
		mutate        func(d *dcaOrderImpl, order *pdca.Order, group *pdca.Group)
		expectedError string
	}{
		{
			name:          "missing order",
			caller:        testAliceAddr,
			orderID:       99,
			expectedError: errOrderNotFound,
		},
		{
			name:          "not the owner",
			caller:        testMalloryAddr,
			orderID:       1,
			expectedError: errNotOrderOwner,
		},
		{
			name:    "missing group",
			caller:  testAliceAddr,
			orderID: 1,
			mutate: func(d *dcaOrderImpl, _ *pdca.Order, group *pdca.Group) {
				d.store.GetGroups().Remove(group.ID())
			},
			expectedError: errGroupNotFound,
		},
		{
			name:    "accrued output past one transfer is invalid state",
			caller:  testAliceAddr,
			orderID: 1,
			mutate: func(_ *dcaOrderImpl, _ *pdca.Order, group *pdca.Group) {
				group.SetAccumulatedOutputPerAmountX128(u256.Zero().Lsh(u256.One(), 200))
			},
			expectedError: errInvalidState,
		},
		{
			name:    "accumulator below the debt",
			caller:  testAliceAddr,
			orderID: 1,
			mutate: func(_ *dcaOrderImpl, order *pdca.Order, _ *pdca.Group) {
				order.SetDebtX128(u256.One())
			},
			expectedError: errInvalidState,
		},
		{
			name:    "missing end-round mark",
			caller:  testAliceAddr,
			orderID: 1,
			mutate: func(_ *dcaOrderImpl, order *pdca.Order, group *pdca.Group) {
				group.RemoveRoundMark(order.EndRound())
			},
			expectedError: "missing mark for round",
		},
		{
			name:    "group order amount below the order",
			caller:  testAliceAddr,
			orderID: 1,
			mutate: func(_ *dcaOrderImpl, _ *pdca.Order, group *pdca.Group) {
				group.SetOrderAmount(1)
			},
			expectedError: "negative order amount",
		},
		{
			name:    "end-round mark keeps an unexplained amount",
			caller:  testAliceAddr,
			orderID: 1,
			mutate: func(_ *dcaOrderImpl, order *pdca.Order, group *pdca.Group) {
				mark := group.GetRoundMark(order.EndRound())
				mark.SetOrderAmount(mark.OrderAmount() + 5)
			},
			expectedError: "still has order amount",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 3)

			if tt.mutate != nil {
				tt.mutate(d, mustOrder(d, orderID), mustGroup(d, testGroupID))
			}

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) { d.CancelOrder(0, rlm, tt.orderID) })
			})
		})
	}
}

func TestClaim(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name             string
		executedRounds   int
		caller           address
		expectPaid       bool
		expectDeleted    bool
		expectedLogsLeft int64
	}{
		// A 4-round order holds the logs 1-3 and 4-4.
		{name: "nothing executed pays nothing", executedRounds: 0, caller: testAliceAddr, expectPaid: false, expectedLogsLeft: 2},
		{name: "a round into a log keeps it", executedRounds: 1, caller: testAliceAddr, expectPaid: true, expectedLogsLeft: 2},
		{name: "keeper delivers before the log is done", executedRounds: 2, caller: testKeeperAddr, expectPaid: true, expectedLogsLeft: 2},
		{name: "a finished log is released", executedRounds: 3, caller: testKeeperAddr, expectPaid: true, expectedLogsLeft: 1},
		{name: "last round completes the order", executedRounds: 4, caller: testKeeperAddr, expectPaid: true, expectDeleted: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 4)

			for i := 0; i < tt.executedRounds; i++ {
				executeDue(cur, d, testGroupID)
			}

			expectedClaimed := d.GetClaimableAmount(orderID)
			ownerBefore, callerBefore := bar.BalanceOf(testAliceAddr), bar.BalanceOf(tt.caller)

			claimed := int64(0)

			callAs(cur, tt.caller, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, orderID) })

			uassert.Equal(t, expectedClaimed, claimed)
			uassert.Equal(t, tt.expectPaid, claimed > 0)
			uassert.Equal(t, claimed, bar.BalanceOf(testAliceAddr)-ownerBefore)

			if tt.caller != testAliceAddr {
				uassert.Equal(t, callerBefore, bar.BalanceOf(tt.caller))
			}

			if tt.expectDeleted {
				_, err := d.getOrder(orderID)
				uassert.ErrorContains(t, err, errOrderNotFound)
				uassert.Equal(t, int64(0), mustGroup(d, testGroupID).ActiveOrderCount())
				uassert.Equal(t, 0, mustGroup(d, testGroupID).RoundMarkCount())
				uassert.Equal(t, 0, d.store.GetExecutionLogs().Size())

				return
			}

			order := mustOrder(d, orderID)
			uassert.Equal(t, tt.expectedLogsLeft, order.ExecutionLogCount())
			uassert.Equal(t, claimed, int64(order.ClaimedAmount().Uint64()))
			uassert.Equal(t, int64(0), d.GetClaimableAmount(orderID))
		})
	}
}

func TestClaimReleasesLogsWithoutPayout(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)

	orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 4)
	for i := 0; i < 3; i++ {
		executeDue(cur, d, testGroupID)
	}

	// As if rounds 1-3 paid out already: nothing to pay, their log to release.
	order := mustOrder(d, orderID)
	order.SetDebtX128(mustGroup(d, testGroupID).AccumulatedOutputPerAmountX128())

	claimed := int64(-1)

	callAs(cur, testKeeperAddr, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, orderID) })

	uassert.Equal(t, int64(0), claimed)
	uassert.Equal(t, int64(1), order.ExecutionLogCount())
	uassert.Equal(t, "0", order.ClaimedAmount().ToString())
}

func TestClaimFails(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		orderID       uint64
		mutate        func(d *dcaOrderImpl, order *pdca.Order, group *pdca.Group)
		expectedError string
	}{
		{name: "missing order", orderID: 99, expectedError: errOrderNotFound},
		{
			name:    "missing group",
			orderID: 1,
			mutate: func(d *dcaOrderImpl, _ *pdca.Order, group *pdca.Group) {
				d.store.GetGroups().Remove(group.ID())
			},
			expectedError: errGroupNotFound,
		},
		{
			name:    "accumulator below the debt",
			orderID: 1,
			mutate: func(_ *dcaOrderImpl, order *pdca.Order, _ *pdca.Group) {
				order.SetDebtX128(u256.One())
			},
			expectedError: errInvalidState,
		},
		{
			name:    "completed order without an end-round reference",
			orderID: 1,
			mutate: func(_ *dcaOrderImpl, order *pdca.Order, group *pdca.Group) {
				mark := group.GetRoundMark(order.EndRound())
				mark.SnapshotAccumulatedOutputPerAmountX128(group.AccumulatedOutputPerAmountX128())
				mark.SetOrderCount(0)
				group.SetRound(order.EndRound())
			},
			expectedError: "negative order count",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 1)

			if tt.mutate != nil {
				tt.mutate(d, mustOrder(d, orderID), mustGroup(d, testGroupID))
			}

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.Claim(0, rlm, tt.orderID) })
			})
		})
	}
}

func TestReleaseExecutionLogs(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		groupRound    uint64
		isFinalized   bool
		expectedCount int64
		expectedLeft  int64
	}{
		// A 7-round order holds the logs 1-3, 4-6, and 7-7.
		{name: "no executed round", groupRound: 0, expectedCount: 0, expectedLeft: 3},
		{name: "a log with a round still to run stays", groupRound: 2, expectedCount: 0, expectedLeft: 3},
		{name: "a finished log", groupRound: 3, expectedCount: 1, expectedLeft: 2},
		{name: "two finished logs", groupRound: 6, expectedCount: 2, expectedLeft: 1},
		{name: "rounds past the order are capped", groupRound: 10, expectedCount: 3, expectedLeft: 0},
		{name: "finalized releases every log", groupRound: 1, isFinalized: true, expectedCount: 3, expectedLeft: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			group := newTestGroup()
			order := newTestOrder(group, 100, 7)
			pdca.AllocateExecutionLogs(d.store.GetExecutionLogs(), order)
			group.SetRound(tt.groupRound)

			released := d.releaseExecutionLogs(testKeeperAddr, "", order, group, tt.isFinalized)

			uassert.Equal(t, tt.expectedCount, released)
			uassert.Equal(t, tt.expectedLeft, order.ExecutionLogCount())
			uassert.Equal(t, int(tt.expectedLeft), d.store.GetExecutionLogs().Size())
		})
	}
}

func TestFinalizeOrder(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		removeMark    bool
		expectedError string
	}{
		{name: "deletes the order and its indexes"},
		{name: "missing end-round mark", removeMark: true, expectedError: errInvalidState},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			group := newTestGroup()
			order := newTestOrder(group, 100, 1)
			group.GetRoundMark(order.EndRound()).SnapshotAccumulatedOutputPerAmountX128(u256.Zero())
			group.SetRound(order.EndRound())
			group.SetActiveOrderCount(1)

			d.store.GetOrders().Set(pdca.OrderKey(order.ID()), order)
			d.store.GetOrdersByOwner().Set(pdca.OwnerOrderKey(order.Owner(), order.ID()), order.ID())
			d.store.GetOrdersByGroup().Set(pdca.GroupOrderKey(group.ID(), order.ID()), order.ID())

			if tt.removeMark {
				group.RemoveRoundMark(order.EndRound())
			}

			err := d.finalizeOrder(order, group)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				uassert.Equal(t, 1, d.store.GetOrders().Size())

				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, int64(0), group.ActiveOrderCount())
			uassert.Equal(t, 0, group.RoundMarkCount())
			uassert.Equal(t, 0, d.store.GetOrders().Size())
			uassert.Equal(t, 0, d.store.GetOrdersByOwner().Size())
			uassert.Equal(t, 0, d.store.GetOrdersByGroup().Size())
		})
	}
}

func TestCreateOrderCreationFee(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name               string
		creationFeeRate    int64
		amountPerExecution int64
		executionCount     int64
		expectedFee        int64
	}{
		{name: "no fee", creationFeeRate: 0, amountPerExecution: 1000, executionCount: 3, expectedFee: 0},
		{name: "fee of the total input", creationFeeRate: 50, amountPerExecution: 1000, executionCount: 4, expectedFee: 20},
		{name: "fee rounds up", creationFeeRate: 50, amountPerExecution: 199, executionCount: 1, expectedFee: 1},
		{name: "smallest fee of one unit", creationFeeRate: 1, amountPerExecution: 1, executionCount: 1, expectedFee: 1},
		{name: "max fee rate", creationFeeRate: maxCreationFeeRate, amountPerExecution: 1000, executionCount: 2, expectedFee: 200},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetCreationFeeRate(tt.creationFeeRate)

			orderAmount := tt.amountPerExecution * tt.executionCount
			fund(cur, testAliceAddr, orderAmount+tt.expectedFee)

			aliceBefore := foo.BalanceOf(testAliceAddr)
			escrowBefore := foo.BalanceOf(testImplAddr)

			callAs(cur, testAliceAddr, func(_ int, rlm realm) {
				d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, tt.amountPerExecution, tt.executionCount)
			})

			uassert.Equal(t, orderAmount+tt.expectedFee, aliceBefore-foo.BalanceOf(testAliceAddr))
			uassert.Equal(t, orderAmount+tt.expectedFee, foo.BalanceOf(testImplAddr)-escrowBefore)
			uassert.Equal(t, tt.expectedFee, d.GetPendingCreationFeeAmount(testFooPath))
			// No fee leaves no ledger entry; the fee is not order input.
			uassert.Equal(t, tt.expectedFee > 0, d.store.GetPendingCreationFees().Has(testFooPath))
			uassert.Equal(t, tt.amountPerExecution, mustGroup(d, testGroupID).OrderAmount())
		})
	}
}

func TestCreateOrderCreationFeeAccumulatesPerToken(cur realm, t *testing.T) {
	ensureStack(cur)

	d := newTestDCAOrder(cur)
	d.store.GetConfig().SetCreationFeeRate(100) // 1%

	fund(cur, testAliceAddr, 3_030)
	createFundedOrderNoFund(cur, d, testAliceAddr, 1000, 1) // 10
	createFundedOrderNoFund(cur, d, testAliceAddr, 1000, 2) // 20
	uassert.Equal(t, int64(30), d.GetPendingCreationFeeAmount(testFooPath))

	// An order selling BAR prepays its fee in BAR.
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	bar.Transfer(cross(cur), testBobAddr, 1_010)
	testing.SetRealm(testing.NewUserRealm(testBobAddr))
	bar.Approve(cross(cur), testImplAddr, testMaxApprove)
	callAs(cur, testBobAddr, func(_ int, rlm realm) {
		d.CreateOrder(0, rlm, testBarPath, testFooPath, intervalMinute, 0, 1000, 1)
	})

	uassert.Equal(t, int64(30), d.GetPendingCreationFeeAmount(testFooPath))
	uassert.Equal(t, int64(10), d.GetPendingCreationFeeAmount(testBarPath))
}

func TestCreateOrderCreationFeeBounds(cur realm, t *testing.T) {
	tests := []struct {
		name               string
		creationFeeRate    int64
		pendingFee         int64
		amountPerExecution int64
		executionCount     int64
		expectedError      string
	}{
		{name: "deposit above the largest int64", creationFeeRate: maxCreationFeeRate, amountPerExecution: math.MaxInt64 / 2, executionCount: 2, expectedError: "overflow"},
		{name: "pending fee above the largest int64", creationFeeRate: 1, pendingFee: math.MaxInt64, amountPerExecution: 1, executionCount: 1, expectedError: "overflow"},
		{name: "negative order amount", creationFeeRate: 1, amountPerExecution: -1, executionCount: 1, expectedError: pdca.ErrInvalidInput.Error()},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetCreationFeeRate(tt.creationFeeRate)

			if tt.pendingFee > 0 {
				d.store.GetPendingCreationFees().Set(testFooPath, tt.pendingFee)
			}

			// Both overflows panic in SafeAddInt64; the rate error is returned.
			err := error(nil)
			call := func() {
				_, _, _, _, err = d.createOrder(0, cur, testAliceAddr, testFooPath, testBarPath, intervalMinute, 0, tt.amountPerExecution, tt.executionCount)
			}

			if tt.amountPerExecution < 0 {
				call()
				uassert.ErrorContains(t, err, tt.expectedError)
				uassert.Equal(t, 0, d.store.GetOrders().Size())

				return
			}

			uassert.PanicsContains(t, cur, tt.expectedError, call)
			uassert.Equal(t, tt.pendingFee, d.GetPendingCreationFeeAmount(testFooPath))
		})
	}
}
