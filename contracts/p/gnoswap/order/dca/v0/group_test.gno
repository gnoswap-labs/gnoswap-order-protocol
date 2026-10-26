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
		{name: "token in", actual: func(g *Group) any { return g.TokenIn() }, expected: testFooPath},
		{name: "token out", actual: func(g *Group) any { return g.TokenOut() }, expected: testBarPath},
		{name: "interval", actual: func(g *Group) any { return g.Interval() }, expected: testMinute},
		{name: "round", actual: func(g *Group) any { return g.Round() }, expected: uint64(0)},
		{name: "rate", actual: func(g *Group) any { return g.Rate() }, expected: int64(0)},
		{name: "next execution at", actual: func(g *Group) any { return g.NextExecutionAt() }, expected: int64(1_000)},
		{name: "last executed at", actual: func(g *Group) any { return g.LastExecutedAt() }, expected: int64(0)},
		{name: "last pool path", actual: func(g *Group) any { return g.LastPoolPath() }, expected: ""},
		{name: "active orders", actual: func(g *Group) any { return g.ActiveOrders() }, expected: int64(0)},
		{name: "accumulator", actual: func(g *Group) any { return g.AccX128().ToString() }, expected: "0"},
		{name: "total amount in", actual: func(g *Group) any { return g.TotalAmountIn().ToString() }, expected: "0"},
		{name: "total amount out", actual: func(g *Group) any { return g.TotalAmountOut().ToString() }, expected: "0"},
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
			set:  func(g *Group, v *u256.Uint) { g.SetAccX128(v) },
			get:  func(g *Group) *u256.Uint { return g.AccX128() },
		},
		{
			name: "total amount in",
			set:  func(g *Group, v *u256.Uint) { g.SetTotalAmountIn(v) },
			get:  func(g *Group) *u256.Uint { return g.TotalAmountIn() },
		},
		{
			name: "total amount out",
			set:  func(g *Group, v *u256.Uint) { g.SetTotalAmountOut(v) },
			get:  func(g *Group) *u256.Uint { return g.TotalAmountOut() },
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
		name               string
		setup              func(g *Group)
		expectedExists     bool
		expectedCount      int
		expectedEndingRate int64
		expectedRefCount   int64
		expectedExecuted   bool
		expectedAccX128    string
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
				mark.SetEndingRate(100)
				mark.SetRefCount(1)
			},
			expectedExists:     true,
			expectedCount:      1,
			expectedEndingRate: 100,
			expectedRefCount:   1,
		},
		{
			name: "existing mark is reused",
			setup: func(g *Group) {
				g.GetOrCreateRoundMark(3).SetEndingRate(100)
				g.GetOrCreateRoundMark(3).SetRefCount(2)
			},
			expectedExists:     true,
			expectedCount:      1,
			expectedEndingRate: 100,
			expectedRefCount:   2,
		},
		{
			name: "snapshot is copied",
			setup: func(g *Group) {
				snapshot := u256.NewUint(55)
				g.GetOrCreateRoundMark(3).SnapshotAccX128(snapshot)
				snapshot.Add(snapshot, u256.One())
			},
			expectedExists:   true,
			expectedCount:    1,
			expectedExecuted: true,
			expectedAccX128:  "55",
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

			uassert.Equal(t, tt.expectedEndingRate, mark.EndingRate())
			uassert.Equal(t, tt.expectedRefCount, mark.RefCount())
			uassert.Equal(t, tt.expectedExecuted, mark.IsExecuted())
			if tt.expectedExecuted {
				uassert.Equal(t, tt.expectedAccX128, mark.AccX128().ToString())
			} else {
				uassert.True(t, mark.AccX128() == nil)
			}
		})
	}
}
