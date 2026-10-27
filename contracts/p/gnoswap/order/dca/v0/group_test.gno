package dca

import (
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"
)

const (
	testFooPath = "gno.land/r/onbloc/foo.FOO"
	testBarPath = "gno.land/r/onbloc/bar.BAR"
)

func newTestGroup() *Group {
	return NewGroup(MakeGroupID(testFooPath, testBarPath, testMinute), testFooPath, testBarPath, testMinute, 1_000)
}

func TestNewGroup(t *testing.T) {
	tests := []struct {
		name     string
		actual   func(g *Group) any
		expected any
	}{
		{name: "id", actual: func(g *Group) any { return g.ID() }, expected: testFooPath + ":" + testBarPath + ":60"},
		{name: "input token", actual: func(g *Group) any { return g.InputToken() }, expected: testFooPath},
		{name: "output token", actual: func(g *Group) any { return g.OutputToken() }, expected: testBarPath},
		{name: "interval", actual: func(g *Group) any { return g.Interval() }, expected: testMinute},
		{name: "round", actual: func(g *Group) any { return g.Round() }, expected: uint64(0)},
		{name: "order amount", actual: func(g *Group) any { return g.OrderAmount() }, expected: int64(0)},
		{name: "next execution timestamp", actual: func(g *Group) any { return g.NextExecutionTimestamp() }, expected: int64(1_000)},
		{name: "last execution timestamp", actual: func(g *Group) any { return g.LastExecutionTimestamp() }, expected: int64(0)},
		{name: "last pool path", actual: func(g *Group) any { return g.LastPoolPath() }, expected: ""},
		{name: "active order count", actual: func(g *Group) any { return g.ActiveOrderCount() }, expected: int64(0)},
		{name: "accumulator", actual: func(g *Group) any { return g.AccumulatedOutputPerAmountX128().ToString() }, expected: "0"},
		{name: "round marks", actual: func(g *Group) any { return g.RoundMarkCount() }, expected: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(newTestGroup()))
		})
	}
}

func TestGroupGettersReturnCopies(t *testing.T) {
	tests := []struct {
		name string
		set  func(g *Group, v *u256.Uint)
		get  func(g *Group) *u256.Uint
	}{
		{
			name: "accumulator",
			set:  func(g *Group, v *u256.Uint) { g.SetAccumulatedOutputPerAmountX128(v) },
			get:  func(g *Group) *u256.Uint { return g.AccumulatedOutputPerAmountX128() },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			tt.set(group, u256.NewUint(7))

			value := tt.get(group)
			value.Add(value, u256.One())

			uassert.Equal(t, "7", tt.get(group).ToString())
		})
	}
}

func TestRoundMark(t *testing.T) {
	tests := []struct {
		name                string
		setup               func(g *Group)
		expectedExists      bool
		expectedCount       int
		expectedOrderAmount int64
		expectedOrderCount  int64
		expectedExecuted    bool
		expectedAccumulated string
	}{
		{
			name:           "missing mark",
			setup:          func(g *Group) {},
			expectedExists: false,
			expectedCount:  0,
		},
		{
			name: "created mark",
			setup: func(g *Group) {
				mark := g.GetOrCreateRoundMark(3)
				mark.SetOrderAmount(100)
				mark.SetOrderCount(1)
			},
			expectedExists:      true,
			expectedCount:       1,
			expectedOrderAmount: 100,
			expectedOrderCount:  1,
		},
		{
			name: "existing mark is reused",
			setup: func(g *Group) {
				g.GetOrCreateRoundMark(3).SetOrderAmount(100)
				g.GetOrCreateRoundMark(3).SetOrderCount(2)
			},
			expectedExists:      true,
			expectedCount:       1,
			expectedOrderAmount: 100,
			expectedOrderCount:  2,
		},
		{
			name: "snapshot is copied",
			setup: func(g *Group) {
				snapshot := u256.NewUint(55)
				g.GetOrCreateRoundMark(3).SnapshotAccumulatedOutputPerAmountX128(snapshot)
				snapshot.Add(snapshot, u256.One())
			},
			expectedExists:      true,
			expectedCount:       1,
			expectedExecuted:    true,
			expectedAccumulated: "55",
		},
		{
			name: "removed mark",
			setup: func(g *Group) {
				g.GetOrCreateRoundMark(3)
				g.RemoveRoundMark(3)
			},
			expectedExists: false,
			expectedCount:  0,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			tt.setup(group)

			mark := group.GetRoundMark(3)
			uassert.Equal(t, tt.expectedExists, mark != nil)
			uassert.Equal(t, tt.expectedCount, group.RoundMarkCount())
			if mark == nil {
				return
			}

			expectedAccumulated := tt.expectedAccumulated
			if expectedAccumulated == "" {
				expectedAccumulated = "0"
			}

			uassert.Equal(t, tt.expectedOrderAmount, mark.OrderAmount())
			uassert.Equal(t, tt.expectedOrderCount, mark.OrderCount())
			uassert.Equal(t, tt.expectedExecuted, mark.IsExecuted())
			uassert.Equal(t, expectedAccumulated, mark.AccumulatedOutputPerAmountX128().ToString())
		})
	}
}

func TestGroupClone(t *testing.T) {
	tests := []struct {
		name   string
		mutate func(clone *Group)
	}{
		{name: "scalar fields", mutate: func(clone *Group) { clone.SetRound(9); clone.SetOrderAmount(9) }},
		{name: "accumulator", mutate: func(clone *Group) { clone.SetAccumulatedOutputPerAmountX128(u256.NewUint(9)) }},
		{name: "round mark", mutate: func(clone *Group) { clone.GetRoundMark(3).SetOrderAmount(9) }},
		{name: "round mark set", mutate: func(clone *Group) { clone.GetOrCreateRoundMark(4) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			group.SetRound(2)
			group.SetOrderAmount(100)
			group.SetAccumulatedOutputPerAmountX128(u256.NewUint(7))
			group.GetOrCreateRoundMark(3).SetOrderAmount(100)

			clone := group.Clone()
			uassert.Equal(t, group.ID(), clone.ID())
			uassert.Equal(t, uint64(2), clone.Round())
			uassert.Equal(t, int64(100), clone.GetRoundMark(3).OrderAmount())

			tt.mutate(clone)

			uassert.Equal(t, uint64(2), group.Round())
			uassert.Equal(t, int64(100), group.OrderAmount())
			uassert.Equal(t, "7", group.AccumulatedOutputPerAmountX128().ToString())
			uassert.Equal(t, int64(100), group.GetRoundMark(3).OrderAmount())
			uassert.Equal(t, 1, group.RoundMarkCount())
		})
	}
}
