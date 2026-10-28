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
	order := pdca.NewOrder(1, testutils.TestAddress("alice"), group, amountPerExecution, executionCount, 1_000, 1)

	roundMark := group.GetOrCreateRoundMark(order.EndRound())
	roundMark.SetOrderAmount(roundMark.OrderAmount() + amountPerExecution)
	roundMark.SetOrderCount(roundMark.OrderCount() + 1)

	return order
}

func TestCalculatePayoutAndDebt(t *testing.T) {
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
		{name: "backwards accumulator is invalid state", rate: 1, endAccX128: u256.Zero(), debtX128: u256.One(), expectedError: errInvalidState},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			payout, _, _, err := calculatePayoutAndDebt(tt.rate, tt.endAccX128, tt.debtX128)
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
			name:          "missing end-round snapshot",
			setup:         func(g *pdca.Group) { g.SetRound(2) },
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
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			for _, orderAmount := range tt.orderAmounts {
				newTestOrder(group, orderAmount, 2)
			}

			if tt.executed {
				group.GetRoundMark(2).SnapshotAccumulatedOutputPerAmountX128(u256.One())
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
