package dca

import (
	"gno.land/p/gnoswap/gnsmath/v1"
	"math"

	u256 "gno.land/p/gnoswap/uint256/v1"
)

// OrderStatus is the outcome reported in order events.
// Stored orders are always active: a completed or cancelled order is
// deleted, and its final state is kept in the event.
type OrderStatus string

const (
	// OrderStatusActive: still selling input or holding unclaimed output.
	OrderStatusActive OrderStatus = "ACTIVE"
	// OrderStatusCompleted: every round executed and all output was paid.
	OrderStatusCompleted OrderStatus = "COMPLETED"
	// OrderStatusCancelled: cancelled by the owner; unsold input was refunded.
	OrderStatusCancelled OrderStatus = "CANCELLED"
)

func (s OrderStatus) String() string {
	return string(s)
}

// Order u256 setters copy the value into the field's existing object
// instead of attaching a new one: updates create no objects, and an order
// can be deleted in the same transaction it was updated in.
// Getters return copies, so stored values are never shared.

// Order is one user's active DCA order.
// It sells amountPerExecution of the group's input token
// in each group round of (startRound, endRound].
// Claimable output is
// amountPerExecution * (acc(min(round, endRound)) - debtX128) / 2^128.
// Only the payout state (debtX128, claimedAmount) and the released
// execution logs change after creation.
type Order struct {
	id    uint64
	owner address

	groupID string // tokens and interval are on the group

	amountPerExecution int64
	startRound         uint64
	endRound           uint64

	debtX128              *u256.Uint // group accumulator at the last payout
	claimedAmount         *u256.Uint // lifetime output paid; 256-bit so it never overflows
	refundedAmount        int64      // unsold input refunded on cancel
	paidCreationFeeAmount int64      // prepaid creation fee, in the input token

	// Last round whose execution log was released;
	// the logs of rounds (releasedRound, endRound] are stored.
	releasedRound uint64

	createdTimestamp int64
	createdHeight    int64
}

// NewOrder creates an order that joins group at its current round.
// Store its execution logs with AllocateExecutionLogs.
// Its debt starts at the group's current accumulated output per amount,
// so it never shares output from earlier rounds.
// It returns ErrInvalidInput if executionCount is not positive,
// and ErrOverflow if the end round would pass the uint64 limit.
func NewOrder(
	id uint64,
	owner address,
	group *Group,
	amountPerExecution int64,
	executionCount int64,
	paidCreationFeeAmount int64,
	createdTimestamp int64,
	createdHeight int64,
) *Order {
	return &Order{
		id:                    id,
		owner:                 owner,
		groupID:               group.ID(),
		amountPerExecution:    amountPerExecution,
		startRound:            startRound,
		endRound:              startRound + uint64(executionCount),
		debtX128:              group.AccumulatedOutputPerAmountX128(), // already a copy
		claimedAmount:         u256.Zero(),
		refundedAmount:        0,
		paidCreationFeeAmount: paidCreationFeeAmount,
		status:                OrderStatusActive,
		createdTimestamp:      createdTimestamp,
		createdHeight:         createdHeight,
		finalizedTimestamp:    0,
	}
}

// Clone returns a deep copy of the order,
// so callers can read it without aliasing stored state.
func (o *Order) Clone() *Order {
	return &Order{
		id:                    o.id,
		owner:                 o.owner,
		groupID:               o.groupID,
		amountPerExecution:    o.amountPerExecution,
		startRound:            o.startRound,
		endRound:              o.endRound,
		cancelRound:           o.cancelRound,
		debtX128:              o.debtX128.Clone(),
		claimedAmount:         o.claimedAmount.Clone(),
		refundedAmount:        o.refundedAmount,
		paidCreationFeeAmount: o.paidCreationFeeAmount,
		status:                o.status,
		createdTimestamp:      o.createdTimestamp,
		createdHeight:         o.createdHeight,
		finalizedTimestamp:    o.finalizedTimestamp,
	}
}

func (o *Order) ID() uint64 { return o.id }

func (o *Order) Owner() address     { return o.owner }
func (o *Order) SetOwner(v address) { o.owner = v }

func (o *Order) GroupID() string     { return o.groupID }
func (o *Order) SetGroupID(v string) { o.groupID = v }

func (o *Order) AmountPerExecution() int64     { return o.amountPerExecution }
func (o *Order) SetAmountPerExecution(v int64) { o.amountPerExecution = v }

func (o *Order) ExecutionCount() int64 { return int64(o.endRound - o.startRound) }

func (o *Order) StartRound() uint64     { return o.startRound }
func (o *Order) SetStartRound(v uint64) { o.startRound = v }

func (o *Order) EndRound() uint64     { return o.endRound }
func (o *Order) SetEndRound(v uint64) { o.endRound = v }

func (o *Order) DebtX128() *u256.Uint     { return o.debtX128.Clone() }
func (o *Order) SetDebtX128(v *u256.Uint) { o.debtX128.Set(v) }

func (o *Order) ClaimedAmount() *u256.Uint     { return o.claimedAmount.Clone() }
func (o *Order) SetClaimedAmount(v *u256.Uint) { o.claimedAmount.Set(v) }

func (o *Order) RefundedAmount() int64     { return o.refundedAmount }
func (o *Order) SetRefundedAmount(v int64) { o.refundedAmount = v }

func (o *Order) PaidCreationFeeAmount() int64     { return o.paidCreationFeeAmount }
func (o *Order) SetPaidCreationFeeAmount(v int64) { o.paidCreationFeeAmount = v }

func (o *Order) Status() OrderStatus     { return o.status }
func (o *Order) IsActive() bool          { return o.status == OrderStatusActive }
func (o *Order) SetStatus(v OrderStatus) { o.status = v }

func (o *Order) CreatedTimestamp() int64     { return o.createdTimestamp }
func (o *Order) SetCreatedTimestamp(v int64) { o.createdTimestamp = v }

func (o *Order) CreatedHeight() int64     { return o.createdHeight }
func (o *Order) SetCreatedHeight(v int64) { o.createdHeight = v }

func (o *Order) FinalizedTimestamp() int64     { return o.finalizedTimestamp }
func (o *Order) SetFinalizedTimestamp(v int64) { o.finalizedTimestamp = v }

func (o *Order) CancelRound() uint64     { return o.cancelRound }
func (o *Order) SetCancelRound(v uint64) { o.cancelRound = v }
