package dca

import (
	"math"
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

var testOwner = testutils.TestAddress("alice")

// newTestOrder creates an order of 3 rounds of 100 that joins
// a group at round 5 with accumulator 42.
func newTestOrder() (*Group, *Order) {
	group := newTestGroup()
	group.SetRound(5)
	group.SetAccumulatedOutputPerAmountX128(u256.NewUint(42))

	return group, mustNewOrder(1, group, 100, 3)
}

// mustNewOrder creates an order of testOwner, panicking on invalid input.
func mustNewOrder(id uint64, group *Group, amountPerExecution int64, executionCount int64) *Order {
	order, err := NewOrder(id, testOwner, group, amountPerExecution, executionCount, 15, 1_234, 10)
	if err != nil {
		panic(err)
	}

	return order
}

func TestNewOrder(t *testing.T) {
	tests := []struct {
		name     string
		actual   func(o *Order) any
		expected any
	}{
		{name: "id", actual: func(o *Order) any { return o.ID() }, expected: uint64(1)},
		{name: "owner", actual: func(o *Order) any { return o.Owner().String() }, expected: testOwner.String()},
		{name: "group id", actual: func(o *Order) any { return o.GroupID() }, expected: newTestGroup().ID()},
		{name: "amount per execution", actual: func(o *Order) any { return o.AmountPerExecution() }, expected: int64(100)},
		{name: "execution count", actual: func(o *Order) any { return o.ExecutionCount() }, expected: int64(3)},
		{name: "joins at the current round", actual: func(o *Order) any { return o.StartRound() }, expected: uint64(5)},
		{name: "ends after its rounds", actual: func(o *Order) any { return o.EndRound() }, expected: uint64(8)},
		{name: "debt is the current accumulator", actual: func(o *Order) any { return o.DebtX128().ToString() }, expected: "42"},
		{name: "nothing claimed", actual: func(o *Order) any { return o.ClaimedAmount().ToString() }, expected: "0"},
		{name: "execution fee rate is snapshotted", actual: func(o *Order) any { return o.ExecutionFeeRate() }, expected: int64(15)},
		{name: "no execution fee charged", actual: func(o *Order) any { return o.ExecutionFeeAmount().ToString() }, expected: "0"},
		{name: "nothing paid out", actual: func(o *Order) any { return o.PaidGrossAmount().ToString() }, expected: "0"},
		{name: "created timestamp", actual: func(o *Order) any { return o.CreatedTimestamp() }, expected: int64(1_234)},
		{name: "created height", actual: func(o *Order) any { return o.CreatedHeight() }, expected: int64(10)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, order := newTestOrder()

			uassert.Equal(t, tt.expected, tt.actual(order))
		})
	}
}

func TestOrderDebtIsSnapshot(t *testing.T) {
	tests := []struct {
		name   string
		mutate func(g *Group, o *Order)
	}{
		{
			name:   "group accumulator advances",
			mutate: func(g *Group, _ *Order) { g.SetAccumulatedOutputPerAmountX128(u256.NewUint(100)) },
		},
		{
			name: "returned debt is changed",
			mutate: func(_ *Group, o *Order) {
				debt := o.DebtX128()
				debt.Add(debt, u256.One())
			},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group, order := newTestOrder()
			tt.mutate(group, order)

			uassert.Equal(t, "42", order.DebtX128().ToString())
		})
	}
}

func TestNewOrderRounds(t *testing.T) {
	tests := []struct {
		name               string
		groupRound         uint64
		executionCount     int64
		expectedStartRound uint64
		expectedEndRound   uint64
	}{
		{name: "fresh group", groupRound: 0, executionCount: 3, expectedStartRound: 0, expectedEndRound: 3},
		{name: "single round", groupRound: 9, executionCount: 1, expectedStartRound: 9, expectedEndRound: 10},
		{name: "end round at the uint64 limit", groupRound: math.MaxUint64 - 1, executionCount: 1, expectedStartRound: math.MaxUint64 - 1, expectedEndRound: math.MaxUint64},
		{name: "many rounds", groupRound: 1, executionCount: 10_000, expectedStartRound: 1, expectedEndRound: 10_001},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			group.SetRound(tt.groupRound)

			order := mustNewOrder(1, group, 100, tt.executionCount)
			uassert.Equal(t, tt.expectedStartRound, order.StartRound())
			uassert.Equal(t, tt.expectedEndRound, order.EndRound())
			uassert.Equal(t, tt.executionCount, order.ExecutionCount())
			// One log covers up to ExecutionLogRoundCount rounds.
			uassert.Equal(t, (tt.executionCount+2)/3, order.ExecutionLogCount())
		})
	}
}

func TestNewOrderRejectsInvalidRounds(t *testing.T) {
	tests := []struct {
		name           string
		groupRound     uint64
		executionCount int64
		expectedError  error
	}{
		{name: "zero rounds", groupRound: 0, executionCount: 0, expectedError: ErrInvalidInput},
		{name: "negative rounds", groupRound: 0, executionCount: -1, expectedError: ErrInvalidInput},
		{name: "smallest int64 rounds", groupRound: 0, executionCount: math.MinInt64, expectedError: ErrInvalidInput},
		{name: "end round past the uint64 limit", groupRound: math.MaxUint64 - 1, executionCount: 2, expectedError: ErrOverflow},
		{name: "joining at the uint64 limit", groupRound: math.MaxUint64, executionCount: 1, expectedError: ErrOverflow},
		{name: "largest rounds near the limit", groupRound: math.MaxUint64 - math.MaxInt64 + 1, executionCount: math.MaxInt64, expectedError: ErrOverflow},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			group.SetRound(tt.groupRound)

			order, err := NewOrder(1, testOwner, group, 100, tt.executionCount, 0, 0, 0)
			uassert.ErrorIs(t, err, tt.expectedError)
			uassert.True(t, order == nil)
		})
	}
}

func TestNewOrderExecutionFeeRate(t *testing.T) {
	tests := []struct {
		name             string
		executionFeeRate int64
		expectedError    error
	}{
		{name: "zero rate", executionFeeRate: 0},
		{name: "default rate", executionFeeRate: 15},
		{name: "maximum rate", executionFeeRate: MaxExecutionFeeRate},
		{name: "above the maximum rate", executionFeeRate: MaxExecutionFeeRate + 1, expectedError: ErrInvalidInput},
		{name: "negative rate", executionFeeRate: -1, expectedError: ErrInvalidInput},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			order, err := NewOrder(1, testOwner, newTestGroup(), 100, 3, tt.executionFeeRate, 0, 0)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				uassert.True(t, order == nil)

				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.executionFeeRate, order.ExecutionFeeRate())
		})
	}
}

func TestOrderPaidGrossAmount(t *testing.T) {
	_, order := newTestOrder()
	order.SetClaimedAmount(u256.NewUint(985))
	order.SetExecutionFeeAmount(u256.NewUint(15))

	paidGrossAmount := order.PaidGrossAmount()
	uassert.Equal(t, "1000", paidGrossAmount.ToString())

	// The result is a copy.
	paidGrossAmount.Add(paidGrossAmount, u256.One())
	uassert.Equal(t, "985", order.ClaimedAmount().ToString())
	uassert.Equal(t, "15", order.ExecutionFeeAmount().ToString())
}

func TestOrderSetters(t *testing.T) {
	maxU256 := u256.Zero().Sub(u256.Zero(), u256.One())

	tests := []struct {
		name     string
		set      func(o *Order, v *u256.Uint)
		get      func(o *Order) *u256.Uint
		value    *u256.Uint
		expected string
	}{
		{
			name:     "debt",
			set:      func(o *Order, v *u256.Uint) { o.SetDebtX128(v) },
			get:      func(o *Order) *u256.Uint { return o.DebtX128() },
			value:    u256.NewUint(77),
			expected: "77",
		},
		{
			name:     "claimed amount",
			set:      func(o *Order, v *u256.Uint) { o.SetClaimedAmount(v) },
			get:      func(o *Order) *u256.Uint { return o.ClaimedAmount() },
			value:    u256.NewUint(math.MaxInt64),
			expected: "9223372036854775807",
		},
		{
			name:     "claimed amount above int64",
			set:      func(o *Order, v *u256.Uint) { o.SetClaimedAmount(v) },
			get:      func(o *Order) *u256.Uint { return o.ClaimedAmount() },
			value:    maxU256,
			expected: maxU256.ToString(),
		},
		{
			name:     "execution fee amount",
			set:      func(o *Order, v *u256.Uint) { o.SetExecutionFeeAmount(v) },
			get:      func(o *Order) *u256.Uint { return o.ExecutionFeeAmount() },
			value:    u256.NewUint(31),
			expected: "31",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, order := newTestOrder()
			tt.set(order, tt.value)

			// The setter copies its input and the getter returns a copy.
			tt.value.Add(tt.value, u256.One())
			value := tt.get(order)
			value.Add(value, u256.One())

			uassert.Equal(t, tt.expected, tt.get(order).ToString())
		})
	}
}

func TestOrderStatusString(t *testing.T) {
	tests := []struct {
		name     string
		status   OrderStatus
		expected string
	}{
		{name: "active", status: OrderStatusActive, expected: "ACTIVE"},
		{name: "completed", status: OrderStatusCompleted, expected: "COMPLETED"},
		{name: "cancelled", status: OrderStatusCancelled, expected: "CANCELLED"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.status.String())
		})
	}
}

func TestOrderClone(t *testing.T) {
	tests := []struct {
		name   string
		mutate func(clone *Order)
	}{
		{name: "debt", mutate: func(clone *Order) { clone.SetDebtX128(u256.NewUint(9)) }},
		{name: "claimed amount", mutate: func(clone *Order) { clone.SetClaimedAmount(u256.NewUint(9)) }},
		{name: "execution fee amount", mutate: func(clone *Order) { clone.SetExecutionFeeAmount(u256.NewUint(9)) }},
		{name: "released round", mutate: func(clone *Order) { clone.releasedRound = clone.EndRound() }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, order := newTestOrder()

			clone := order.Clone()
			uassert.Equal(t, order.ID(), clone.ID())
			uassert.Equal(t, order.EndRound(), clone.EndRound())

			tt.mutate(clone)

			uassert.Equal(t, "42", order.DebtX128().ToString())
			uassert.Equal(t, "0", order.ClaimedAmount().ToString())
			uassert.Equal(t, "0", order.ExecutionFeeAmount().ToString())
			uassert.Equal(t, int64(1), order.ExecutionLogCount())
		})
	}
}

func TestOrderCloneCopiesFields(t *testing.T) {
	_, order := newTestOrder()
	order.SetClaimedAmount(u256.NewUint(5))
	order.SetExecutionFeeAmount(u256.NewUint(2))
	order.releasedRound = 6

	clone := order.Clone()

	tests := []struct {
		name     string
		actual   any
		expected any
	}{
		{name: "id", actual: clone.ID(), expected: uint64(1)},
		{name: "owner", actual: clone.Owner().String(), expected: testOwner.String()},
		{name: "group id", actual: clone.GroupID(), expected: order.GroupID()},
		{name: "amount per execution", actual: clone.AmountPerExecution(), expected: int64(100)},
		{name: "start round", actual: clone.StartRound(), expected: uint64(5)},
		{name: "end round", actual: clone.EndRound(), expected: uint64(8)},
		{name: "debt", actual: clone.DebtX128().ToString(), expected: "42"},
		{name: "claimed amount", actual: clone.ClaimedAmount().ToString(), expected: "5"},
		{name: "execution fee rate", actual: clone.ExecutionFeeRate(), expected: int64(15)},
		{name: "execution fee amount", actual: clone.ExecutionFeeAmount().ToString(), expected: "2"},
		{name: "unreleased logs", actual: clone.ExecutionLogCount(), expected: int64(1)},
		{name: "created timestamp", actual: clone.CreatedTimestamp(), expected: int64(1_234)},
		{name: "created height", actual: clone.CreatedHeight(), expected: int64(10)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual)
		})
	}
}

func TestExecutionLogCount(t *testing.T) {
	tests := []struct {
		name           string
		executionCount int64
		expected       int64
	}{
		{name: "one round", executionCount: 1, expected: 1},
		{name: "a full log", executionCount: 3, expected: 1},
		{name: "one past a full log", executionCount: 4, expected: 2},
		{name: "the default maximum", executionCount: 1_000, expected: 334},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, order := newTestOrderOfRounds(tt.executionCount)

			uassert.Equal(t, tt.expected, order.ExecutionLogCount())
			uassert.Equal(t, tt.expected, order.Clone().ExecutionLogCount())
		})
	}
}

// TestExecutionLogCountOfLargestOrder counts the logs of an order whose
// rounds reach the largest int64 without allocating them.
func TestExecutionLogCountOfLargestOrder(t *testing.T) {
	group, _ := newTestOrder()
	order := mustNewOrder(1, group, 1, math.MaxInt64)

	// math.MaxInt64 = 3 * 3074457345618258602 + 1, so one more log.
	uassert.Equal(t, int64(3074457345618258603), order.ExecutionLogCount())
}
