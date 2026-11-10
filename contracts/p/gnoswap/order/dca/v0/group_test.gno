package dca

import (
	"math"
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"
)

const (
	testFooPath = "gno.land/r/onbloc/foo.FOO"
	testBarPath = "gno.land/r/onbloc/bar.BAR"
)

func newTestGroup() *Group {
	return NewGroup(MakeGroupID(testFooPath, testBarPath, testMinute, 0), testFooPath, testBarPath, testMinute, 0, 1_000)
}

func TestNewGroup(t *testing.T) {
	tests := []struct {
		name     string
		actual   func(g *Group) any
		expected any
	}{
		{name: "id", actual: func(g *Group) any { return g.ID() }, expected: testFooPath + ":" + testBarPath + ":60:0"},
		{name: "input token", actual: func(g *Group) any { return g.InputToken() }, expected: testFooPath},
		{name: "output token", actual: func(g *Group) any { return g.OutputToken() }, expected: testBarPath},
		{name: "interval", actual: func(g *Group) any { return g.Interval() }, expected: testMinute},
		{name: "slot offset", actual: func(g *Group) any { return g.SlotOffset() }, expected: int64(0)},
		{name: "round", actual: func(g *Group) any { return g.Round() }, expected: uint64(0)},
		{name: "order amount", actual: func(g *Group) any { return g.OrderAmount() }, expected: int64(0)},
		{name: "next execution timestamp", actual: func(g *Group) any { return g.NextExecutionTimestamp() }, expected: int64(1_000)},
		{name: "active order count", actual: func(g *Group) any { return g.ActiveOrderCount() }, expected: int64(0)},
		{name: "max execution fee rate", actual: func(g *Group) any { return g.MaxExecutionFeeRate() }, expected: int64(0)},
		{name: "accumulator", actual: func(g *Group) any { return g.AccumulatedOutputPerAmountX128().ToString() }, expected: "0"},
		{name: "round marks", actual: func(g *Group) any { return g.RoundMarkCount() }, expected: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(newTestGroup()))
		})
	}
}

func TestGroupSetters(t *testing.T) {
	tests := []struct {
		name     string
		set      func(g *Group)
		get      func(g *Group) any
		expected any
	}{
		{name: "round", set: func(g *Group) { g.SetRound(7) }, get: func(g *Group) any { return g.Round() }, expected: uint64(7)},
		{name: "round at the uint64 limit", set: func(g *Group) { g.SetRound(^uint64(0)) }, get: func(g *Group) any { return g.Round() }, expected: ^uint64(0)},
		{name: "order amount", set: func(g *Group) { g.SetOrderAmount(500) }, get: func(g *Group) any { return g.OrderAmount() }, expected: int64(500)},
		{name: "order amount at the int64 limit", set: func(g *Group) { g.SetOrderAmount(math.MaxInt64) }, get: func(g *Group) any { return g.OrderAmount() }, expected: int64(math.MaxInt64)},
		{name: "next execution timestamp", set: func(g *Group) { g.SetNextExecutionTimestamp(2_000) }, get: func(g *Group) any { return g.NextExecutionTimestamp() }, expected: int64(2_000)},
		{name: "active order count", set: func(g *Group) { g.SetActiveOrderCount(3) }, get: func(g *Group) any { return g.ActiveOrderCount() }, expected: int64(3)},
		{name: "max execution fee rate", set: func(g *Group) { g.SetMaxExecutionFeeRate(30) }, get: func(g *Group) any { return g.MaxExecutionFeeRate() }, expected: int64(30)},
		{name: "accumulator", set: func(g *Group) { g.SetAccumulatedOutputPerAmountX128(u256.NewUint(9)) }, get: func(g *Group) any { return g.AccumulatedOutputPerAmountX128().ToString() }, expected: "9"},
		{
			name:     "accumulator at the u256 limit",
			set:      func(g *Group) { g.SetAccumulatedOutputPerAmountX128(u256.Zero().Sub(u256.Zero(), u256.One())) },
			get:      func(g *Group) any { return g.AccumulatedOutputPerAmountX128().ToString() },
			expected: "115792089237316195423570985008687907853269984665640564039457584007913129639935",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			tt.set(group)

			uassert.Equal(t, tt.expected, tt.get(group))
		})
	}
}

func TestNewGroupWithSlot(t *testing.T) {
	group := NewGroup(MakeGroupID(testFooPath, testBarPath, testDay, 9*testHour), testFooPath, testBarPath, testDay, 9*testHour, 32_400)

	uassert.Equal(t, testDay, group.Interval())
	uassert.Equal(t, 9*testHour, group.SlotOffset())
	uassert.Equal(t, int64(32_400), group.NextExecutionTimestamp())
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

func TestGroupSetterCopiesInput(t *testing.T) {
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
		{
			name: "round mark snapshot",
			set:  func(g *Group, v *u256.Uint) { g.GetOrCreateRoundMark(3).SnapshotAccumulatedOutputPerAmountX128(v) },
			get:  func(g *Group) *u256.Uint { return g.GetRoundMark(3).AccumulatedOutputPerAmountX128() },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			input := u256.NewUint(7)
			tt.set(group, input)
			input.Add(input, u256.One())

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
		{
			name:           "removing a missing mark is a no-op",
			setup:          func(g *Group) { g.RemoveRoundMark(3) },
			expectedExists: false,
			expectedCount:  0,
		},
		{
			name: "marks of other rounds",
			setup: func(g *Group) {
				g.GetOrCreateRoundMark(2)
				g.GetOrCreateRoundMark(4)
			},
			expectedExists: false,
			expectedCount:  2,
		},
		{
			name: "removing another round keeps the mark",
			setup: func(g *Group) {
				g.GetOrCreateRoundMark(3).SetOrderCount(1)
				g.GetOrCreateRoundMark(4)
				g.RemoveRoundMark(4)
			},
			expectedExists:     true,
			expectedCount:      1,
			expectedOrderCount: 1,
		},
		{
			name: "snapshot of the u256 limit",
			setup: func(g *Group) {
				g.GetOrCreateRoundMark(3).SnapshotAccumulatedOutputPerAmountX128(u256.Zero().Sub(u256.Zero(), u256.One()))
			},
			expectedExists:      true,
			expectedCount:       1,
			expectedAccumulated: "115792089237316195423570985008687907853269984665640564039457584007913129639935",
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
			uassert.Equal(t, expectedAccumulated, mark.AccumulatedOutputPerAmountX128().ToString())
		})
	}
}

func TestRoundMarkClone(t *testing.T) {
	tests := []struct {
		name   string
		mutate func(clone *RoundMark)
	}{
		{name: "order amount", mutate: func(clone *RoundMark) { clone.SetOrderAmount(9) }},
		{name: "order count", mutate: func(clone *RoundMark) { clone.SetOrderCount(9) }},
		{name: "snapshot", mutate: func(clone *RoundMark) { clone.SnapshotAccumulatedOutputPerAmountX128(u256.NewUint(9)) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			mark := newTestGroup().GetOrCreateRoundMark(3)
			mark.SetOrderAmount(100)
			mark.SetOrderCount(2)

			clone := mark.Clone()
			uassert.Equal(t, int64(100), clone.OrderAmount())
			uassert.Equal(t, int64(2), clone.OrderCount())

			tt.mutate(clone)

			uassert.Equal(t, int64(100), mark.OrderAmount())
			uassert.Equal(t, int64(2), mark.OrderCount())
			uassert.Equal(t, "0", mark.AccumulatedOutputPerAmountX128().ToString())
		})
	}
}

func TestGroupCloneCopiesFields(t *testing.T) {
	group := NewGroup(MakeGroupID(testFooPath, testBarPath, testDay, 9*testHour), testFooPath, testBarPath, testDay, 9*testHour, 32_400)
	group.SetRound(4)
	group.SetOrderAmount(300)
	group.SetActiveOrderCount(2)
	group.SetMaxExecutionFeeRate(30)
	group.SetAccumulatedOutputPerAmountX128(u256.NewUint(11))
	group.GetOrCreateRoundMark(5).SnapshotAccumulatedOutputPerAmountX128(u256.NewUint(11))

	clone := group.Clone()

	tests := []struct {
		name     string
		actual   any
		expected any
	}{
		{name: "id", actual: clone.ID(), expected: group.ID()},
		{name: "input token", actual: clone.InputToken(), expected: testFooPath},
		{name: "output token", actual: clone.OutputToken(), expected: testBarPath},
		{name: "interval", actual: clone.Interval(), expected: testDay},
		{name: "slot offset", actual: clone.SlotOffset(), expected: 9 * testHour},
		{name: "round", actual: clone.Round(), expected: uint64(4)},
		{name: "order amount", actual: clone.OrderAmount(), expected: int64(300)},
		{name: "next execution timestamp", actual: clone.NextExecutionTimestamp(), expected: int64(32_400)},
		{name: "active order count", actual: clone.ActiveOrderCount(), expected: int64(2)},
		{name: "max execution fee rate", actual: clone.MaxExecutionFeeRate(), expected: int64(30)},
		{name: "accumulator", actual: clone.AccumulatedOutputPerAmountX128().ToString(), expected: "11"},
		{name: "round mark count", actual: clone.RoundMarkCount(), expected: 1},
		{name: "round mark snapshot", actual: clone.GetRoundMark(5).AccumulatedOutputPerAmountX128().ToString(), expected: "11"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual)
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

func TestGroupCloneWithoutRoundMarks(t *testing.T) {
	tests := []struct {
		name   string
		mutate func(clone *Group)
	}{
		{name: "scalar fields", mutate: func(clone *Group) { clone.SetRound(9); clone.SetOrderAmount(9) }},
		{name: "accumulator", mutate: func(clone *Group) { clone.SetAccumulatedOutputPerAmountX128(u256.NewUint(9)) }},
		{name: "round mark set", mutate: func(clone *Group) { clone.GetOrCreateRoundMark(3).SetOrderAmount(9) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			group.SetRound(2)
			group.SetOrderAmount(100)
			group.SetActiveOrderCount(1)
			group.SetNextExecutionTimestamp(600)
			group.SetAccumulatedOutputPerAmountX128(u256.NewUint(7))
			group.GetOrCreateRoundMark(3).SetOrderAmount(100)

			clone := group.CloneWithoutRoundMarks()
			uassert.Equal(t, group.ID(), clone.ID())
			uassert.Equal(t, group.InputToken(), clone.InputToken())
			uassert.Equal(t, group.OutputToken(), clone.OutputToken())
			uassert.Equal(t, group.Interval(), clone.Interval())
			uassert.Equal(t, group.SlotOffset(), clone.SlotOffset())
			uassert.Equal(t, uint64(2), clone.Round())
			uassert.Equal(t, int64(100), clone.OrderAmount())
			uassert.Equal(t, int64(1), clone.ActiveOrderCount())
			uassert.Equal(t, int64(600), clone.NextExecutionTimestamp())
			uassert.Equal(t, "7", clone.AccumulatedOutputPerAmountX128().ToString())
			uassert.Equal(t, 0, clone.RoundMarkCount())
			uassert.True(t, clone.GetRoundMark(3) == nil)

			tt.mutate(clone)

			uassert.Equal(t, uint64(2), group.Round())
			uassert.Equal(t, int64(100), group.OrderAmount())
			uassert.Equal(t, "7", group.AccumulatedOutputPerAmountX128().ToString())
			uassert.Equal(t, int64(100), group.GetRoundMark(3).OrderAmount())
			uassert.Equal(t, 1, group.RoundMarkCount())
		})
	}
}
