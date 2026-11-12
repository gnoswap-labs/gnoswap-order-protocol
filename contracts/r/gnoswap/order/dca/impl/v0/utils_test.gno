package impl

import (
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

func newTestGroup() *pdca.Group {
	return pdca.NewGroup(
		pdca.MakeGroupID(testFooPath, testBarPath, intervalMinute, 0),
		testFooPath,
		testBarPath,
		intervalMinute,
		0,
		1_000,
	)
}

// newTestOrder adds an order and its end-round mark to group,
// as CreateOrder does.
func newTestOrder(group *pdca.Group, amountPerExecution int64, executionCount int64) *pdca.Order {
	order, err := pdca.NewOrder(1, testutils.TestAddress("alice"), group, amountPerExecution, executionCount, 0, 1_000, 1)
	if err != nil {
		panic(err)
	}

	roundMark := group.GetOrCreateRoundMark(order.EndRound())
	roundMark.SetOrderAmount(roundMark.OrderAmount() + amountPerExecution)
	roundMark.SetOrderCount(roundMark.OrderCount() + 1)

	return order
}

func TestCalculatePayout(t *testing.T) {
	tests := []struct {
		name           string
		rate           int64
		endAccX128     *u256.Uint
		debtX128       *u256.Uint
		expectedPayout int64
		expectedError  string
	}{
		{name: "pays accrued output", rate: 1, endAccX128: pdca.Q128(), debtX128: u256.Zero(), expectedPayout: 1},
		{name: "nothing accrued", rate: 1, endAccX128: u256.One(), debtX128: u256.One(), expectedPayout: 0},
		{name: "past one transfer is invalid state", rate: 1, endAccX128: u256.Zero().Lsh(u256.One(), 200), debtX128: u256.Zero(), expectedError: errInvalidState},
		{name: "backwards accumulator is invalid state", rate: 1, endAccX128: u256.Zero(), debtX128: u256.One(), expectedError: errInvalidState},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			payout, err := calculatePayout(tt.rate, tt.endAccX128, tt.debtX128)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedPayout, payout)
		})
	}
}

func TestGetOrderEndAccumulatedOutputPerAmountX128(t *testing.T) {
	tests := []struct {
		name                      string
		setup                     func(g *pdca.Group)
		expectedAccX128           string
		expectedLastRoundExecuted bool
		expectedError             string
	}{
		{
			name: "mid-order uses the live accumulator",
			setup: func(g *pdca.Group) {
				g.SetRound(1)
				g.SetAccumulatedOutputPerAmountX128(u256.NewUint(10))
			},
			expectedAccX128:           "10",
			expectedLastRoundExecuted: false,
		},
		{
			name: "after the last round uses the end-round snapshot",
			setup: func(g *pdca.Group) {
				g.GetRoundMark(2).SnapshotAccumulatedOutputPerAmountX128(u256.NewUint(20))
				g.SetRound(5)
				g.SetAccumulatedOutputPerAmountX128(u256.NewUint(999))
			},
			expectedAccX128:           "20",
			expectedLastRoundExecuted: true,
		},
		{
			name: "last round snapshot is valid once the group round reaches it",
			setup: func(g *pdca.Group) {
				g.GetRoundMark(2).SnapshotAccumulatedOutputPerAmountX128(u256.NewUint(20))
				g.SetRound(2)
				g.SetAccumulatedOutputPerAmountX128(u256.NewUint(20))
			},
			expectedAccX128:           "20",
			expectedLastRoundExecuted: true,
		},
		{
			name: "one round before the end uses the live accumulator",
			setup: func(g *pdca.Group) {
				g.GetRoundMark(2).SnapshotAccumulatedOutputPerAmountX128(u256.NewUint(20))
				g.SetRound(1)
				g.SetAccumulatedOutputPerAmountX128(u256.NewUint(7))
			},
			expectedAccX128:           "7",
			expectedLastRoundExecuted: false,
		},
		{
			name: "missing end-round mark",
			setup: func(g *pdca.Group) {
				g.RemoveRoundMark(2)
				g.SetRound(2)
			},
			expectedError: errInvalidState,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			order := newTestOrder(group, 100, 2)
			tt.setup(group)

			acc, isLastRoundExecuted, err := getOrderEndAccumulatedOutputPerAmountX128(order, group)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedAccX128, acc.ToString())
			uassert.Equal(t, tt.expectedLastRoundExecuted, isLastRoundExecuted)
		})
	}
}

func TestReleaseRoundMark(t *testing.T) {
	tests := []struct {
		name               string
		orderAmounts       []int64 // orders ending at round 2
		executed           bool
		groupRound         uint64 // overrides the round set by executed
		expectedRemoved    bool
		expectedOrderCount int64
		expectedError      string
	}{
		{
			name:               "keeps a mark another order references",
			orderAmounts:       []int64{100, 50},
			executed:           true,
			expectedRemoved:    false,
			expectedOrderCount: 1,
		},
		{
			name:            "removes the last reference",
			orderAmounts:    []int64{100},
			executed:        true,
			expectedRemoved: true,
		},
		{
			// The group round reaching the mark is what marks it executed.
			name:            "group round past the mark",
			orderAmounts:    []int64{100},
			executed:        true,
			groupRound:      5,
			expectedRemoved: true,
		},
		{
			name:          "missing mark",
			orderAmounts:  []int64{},
			expectedError: errInvalidState,
		},
		{
			// An unexecuted mark needs its order amount removed (by cancel) first.
			name:          "unexecuted mark with order amount",
			orderAmounts:  []int64{100},
			executed:      false,
			expectedError: errInvalidState,
		},
		{
			name:            "unexecuted mark without order amount",
			orderAmounts:    []int64{0},
			executed:        false,
			expectedRemoved: true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			for _, orderAmount := range tt.orderAmounts {
				newTestOrder(group, orderAmount, 2)
			}

			if tt.executed {
				group.GetRoundMark(2).SnapshotAccumulatedOutputPerAmountX128(u256.One())
				group.SetRound(2)
			}

			if tt.groupRound != 0 {
				group.SetRound(tt.groupRound)
			}

			err := releaseRoundMark(group, 2)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)

			mark := group.GetRoundMark(2)
			uassert.Equal(t, tt.expectedRemoved, mark == nil)

			if mark != nil {
				uassert.Equal(t, tt.expectedOrderCount, mark.OrderCount())
			}
		})
	}
}

func TestReleaseRoundMarkWithoutReferences(t *testing.T) {
	group := newTestGroup()
	group.GetOrCreateRoundMark(2) // no order references it

	uassert.ErrorContains(t, releaseRoundMark(group, 2), "negative order count")
	uassert.True(t, group.GetRoundMark(2) != nil, "the mark is kept")
}

func TestRescheduleGroup(cur realm, t *testing.T) {
	tests := []struct {
		name              string
		orderAmount       int64 // before
		newOrderAmount    int64
		nextTimestamp     int64
		expectedError     string
		expectedScheduled string // schedule key, "" when unscheduled
	}{
		{name: "schedules an idle group", orderAmount: 0, newOrderAmount: 100, nextTimestamp: 2_000, expectedScheduled: pdca.ScheduleKey(2_000, testGroupID)},
		{name: "moves a scheduled group", orderAmount: 100, newOrderAmount: 300, nextTimestamp: 3_000, expectedScheduled: pdca.ScheduleKey(3_000, testGroupID)},
		{name: "unschedules a group left idle", orderAmount: 100, newOrderAmount: 0, nextTimestamp: 3_000},
		{name: "idle stays unscheduled", orderAmount: 0, newOrderAmount: 0, nextTimestamp: 3_000},
		{name: "negative order amount", orderAmount: 100, newOrderAmount: -1, nextTimestamp: 3_000, expectedError: errInvalidState, expectedScheduled: pdca.ScheduleKey(1_000, testGroupID)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			group := newTestGroup() // due at 1000
			d.store.GetGroups().Set(group.ID(), group)
			uassert.NoError(t, d.rescheduleGroup(group, tt.orderAmount, 1_000))

			err := d.rescheduleGroup(group, tt.newOrderAmount, tt.nextTimestamp)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				uassert.Equal(t, tt.orderAmount, group.OrderAmount())
			} else {
				uassert.NoError(t, err)
				uassert.Equal(t, tt.newOrderAmount, group.OrderAmount())
				uassert.Equal(t, tt.nextTimestamp, group.NextExecutionTimestamp())
			}

			scheduled := d.store.GetScheduledGroups()
			if tt.expectedScheduled == "" {
				uassert.Equal(t, 0, scheduled.Size())
				return
			}

			uassert.Equal(t, 1, scheduled.Size())
			uassert.Equal(t, testGroupID, scheduled.Get(tt.expectedScheduled))
			uassert.Equal(t, getScheduleKey(group), tt.expectedScheduled)
		})
	}
}

func TestGetOrderWithGroup(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		storeOrder    bool
		storeGroup    bool
		expectedError string
	}{
		{name: "order and group", storeOrder: true, storeGroup: true},
		{name: "missing order", storeOrder: false, storeGroup: true, expectedError: errOrderNotFound},
		{name: "missing group", storeOrder: true, storeGroup: false, expectedError: errGroupNotFound},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			group := newTestGroup()
			order := newTestOrder(group, 100, 1)

			if tt.storeOrder {
				d.store.GetOrders().Set(pdca.OrderKey(order.ID()), order)
			}

			if tt.storeGroup {
				d.store.GetGroups().Set(group.ID(), group)
			}

			gotOrder, gotGroup, err := d.getOrderWithGroup(order.ID())
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				uassert.True(t, gotOrder == nil && gotGroup == nil)

				return
			}

			uassert.NoError(t, err)
			uassert.True(t, gotOrder == order, "the stored order")
			uassert.True(t, gotGroup == group, "the stored group")
		})
	}
}
