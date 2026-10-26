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

	accDebtX128 *u256.Uint // group accumulator at the last settlement
	claimedOut  *u256.Uint // lifetime output paid; 256-bit so it never overflows
	refundedIn  int64      // unsold input refunded on cancel
	feePaid     int64      // prepaid creation fee, in the input token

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
	totalExecutions int64,
	feePaid int64,
	createdAt int64,
	createdAtHeight int64,
) *Order {
	return &Order{
		id:                 id,
		owner:              owner,
		groupID:            group.ID(),
		amountPerExecution: amountPerExecution,
		startRound:         group.Round(),
		endRound:           group.Round() + uint64(totalExecutions),
		accDebtX128:        group.AccX128(), // already a copy
		claimedOut:         u256.Zero(),
		refundedIn:         0,
		feePaid:            feePaid,
		status:             OrderStatusActive,
		createdAt:          createdAt,
		createdAtH:         createdAtHeight,
		finalizedAt:        0,
	}
}

func (o *Order) ID() uint64                  { return o.id }
func (o *Order) Owner() address              { return o.owner }
func (o *Order) GroupID() string             { return o.groupID }
func (o *Order) AmountPerExecution() int64   { return o.amountPerExecution }
func (o *Order) TotalExecutions() int64      { return int64(o.endRound - o.startRound) }
func (o *Order) StartRound() uint64          { return o.startRound }
func (o *Order) EndRound() uint64            { return o.endRound }
func (o *Order) AccDebtX128() *u256.Uint     { return o.accDebtX128.Clone() }
func (o *Order) ClaimedOut() *u256.Uint      { return o.claimedOut.Clone() }
func (o *Order) RefundedIn() int64           { return o.refundedIn }
func (o *Order) FeePaid() int64              { return o.feePaid }
func (o *Order) Status() OrderStatus         { return o.status }
func (o *Order) CreatedAt() int64            { return o.createdAt }
func (o *Order) CreatedAtHeight() int64      { return o.createdAtH }
func (o *Order) FinalizedAt() int64          { return o.finalizedAt }
func (o *Order) CancelRound() uint64         { return o.cancelRound }
func (o *Order) SetCancelRound(v uint64)     { o.cancelRound = v }
func (o *Order) IsActive() bool              { return o.status == OrderStatusActive }
func (o *Order) SetAccDebtX128(v *u256.Uint) { o.accDebtX128.Set(v) }
func (o *Order) SetClaimedOut(v *u256.Uint)  { o.claimedOut.Set(v) }
func (o *Order) SetRefundedIn(v int64)       { o.refundedIn = v }
func (o *Order) SetStatus(v OrderStatus)     { o.status = v }
func (o *Order) SetFinalizedAt(v int64)      { o.finalizedAt = v }
