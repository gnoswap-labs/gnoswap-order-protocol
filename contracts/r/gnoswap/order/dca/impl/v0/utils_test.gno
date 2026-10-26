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
		pdca.MakeGroupID(testFooPath, testBarPath, intervalMinute),
		testFooPath,
		testBarPath,
		intervalMinute,
		1_000,
	)
}

// newTestOrder adds an order and its end-round mark to group,
// as CreateOrder does.
func newTestOrder(group *pdca.Group, rate int64, totalExecutions int64) *pdca.Order {
	order := pdca.NewOrder(1, testutils.TestAddress("alice"), group, rate, totalExecutions, 0, 1_000, 1)

	mark := group.GetOrCreateRoundMark(order.EndRound())
	mark.SetEndingRate(mark.EndingRate() + rate)
	mark.SetRefCount(mark.RefCount() + 1)

	return order
}

func TestSettle(t *testing.T) {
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
			payout, _, _, err := settle(tt.rate, tt.endAccX128, tt.debtX128)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedPayout, payout)
		})
	}
}

func TestSettlementAcc(t *testing.T) {
	tests := []struct {
		name             string
		setup            func(g *pdca.Group)
		expectedAccX128  string
		expectedFinished bool
		expectedError    string
	}{
		{
			name: "mid-order uses the live accumulator",
			setup: func(g *pdca.Group) {
				g.SetRound(1)
				g.SetAccX128(u256.NewUint(10))
			},
			expectedAccX128:  "10",
			expectedFinished: false,
		},
		{
			name: "after the last round uses the end-round snapshot",
			setup: func(g *pdca.Group) {
				g.GetRoundMark(2).SnapshotAccX128(u256.NewUint(20))
				g.SetRound(5)
				g.SetAccX128(u256.NewUint(999))
			},
			expectedAccX128:  "20",
			expectedFinished: true,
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

			acc, finished, err := settlementAcc(order, group)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedAccX128, acc.ToString())
			uassert.Equal(t, tt.expectedFinished, finished)
		})
	}
}

func TestExecutedRounds(t *testing.T) {
	tests := []struct {
		name        string
		round       uint64
		cancelRound uint64 // 0 keeps the order active
		expected    uint64
	}{
		{name: "before the first round", round: 0, expected: 0},
		{name: "mid-order", round: 2, expected: 2},
		{name: "capped at the end round", round: 10, expected: 3},
		{name: "cancelled order stops at its cancel round", round: 10, cancelRound: 1, expected: 1},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			order := newTestOrder(group, 100, 3)
			group.SetRound(tt.round)
			if tt.cancelRound > 0 {
				order.SetStatus(pdca.OrderStatusCancelled)
				order.SetCancelRound(tt.cancelRound)
			}

			uassert.Equal(t, tt.expected, executedRounds(order, group))
		})
	}
}

func TestReleaseRoundMark(t *testing.T) {
	tests := []struct {
		name             string
		rates            []int64 // orders ending at round 2
		executed         bool
		expectedRemoved  bool
		expectedRefCount int64
		expectedError    string
	}{
		{
			name:             "keeps a mark another order references",
			rates:            []int64{100, 50},
			executed:         true,
			expectedRemoved:  false,
			expectedRefCount: 1,
		},
		{
			name:            "removes the last reference",
			rates:           []int64{100},
			executed:        true,
			expectedRemoved: true,
		},
		{
			name:          "missing mark",
			rates:         []int64{},
			expectedError: errInvalidState,
		},
		{
			// An unexecuted mark needs its ending rate removed (by cancel) first.
			name:          "unexecuted mark with ending rate",
			rates:         []int64{100},
			executed:      false,
			expectedError: errInvalidState,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			for _, rate := range tt.rates {
				newTestOrder(group, rate, 2)
			}
			if tt.executed {
				group.GetRoundMark(2).SnapshotAccX128(u256.One())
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
				uassert.Equal(t, tt.expectedRefCount, mark.RefCount())
			}
		})
	}
}
