package dca

import (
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

	return group, NewOrder(1, testOwner, group, 100, 3, 9, 1_234, 10)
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
		{name: "nothing refunded", actual: func(o *Order) any { return o.RefundedAmount() }, expected: int64(0)},
		{name: "paid creation fee amount", actual: func(o *Order) any { return o.PaidCreationFeeAmount() }, expected: int64(9)},
		{name: "status", actual: func(o *Order) any { return o.Status().String() }, expected: "ACTIVE"},
		{name: "active", actual: func(o *Order) any { return o.IsActive() }, expected: true},
		{name: "created timestamp", actual: func(o *Order) any { return o.CreatedTimestamp() }, expected: int64(1_234)},
		{name: "created height", actual: func(o *Order) any { return o.CreatedHeight() }, expected: int64(10)},
		{name: "not finalized", actual: func(o *Order) any { return o.FinalizedTimestamp() }, expected: int64(0)},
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
		{name: "status", mutate: func(clone *Order) { clone.SetStatus(OrderStatusCancelled) }},
		{name: "debt", mutate: func(clone *Order) { clone.SetDebtX128(u256.NewUint(9)) }},
		{name: "claimed amount", mutate: func(clone *Order) { clone.SetClaimedAmount(u256.NewUint(9)) }},
		{name: "paid creation fee amount", mutate: func(clone *Order) { clone.SetPaidCreationFeeAmount(1) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, order := newTestOrder()

			clone := order.Clone()
			uassert.Equal(t, order.ID(), clone.ID())
			uassert.Equal(t, order.EndRound(), clone.EndRound())
			uassert.Equal(t, order.PaidCreationFeeAmount(), clone.PaidCreationFeeAmount())

			tt.mutate(clone)

			uassert.Equal(t, "ACTIVE", order.Status().String())
			uassert.Equal(t, "42", order.DebtX128().ToString())
			uassert.Equal(t, "0", order.ClaimedAmount().ToString())
			uassert.Equal(t, int64(9), order.PaidCreationFeeAmount())
		})
	}
}
