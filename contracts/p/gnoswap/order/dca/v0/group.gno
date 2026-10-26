package dca

import (
	u256 "gno.land/p/gnoswap/uint256/v1"
	bptree "gno.land/p/nt/bptree/v0"
)

// Group aggregates the orders selling tokenIn for tokenOut
// at the same interval.
// A round sells the sum of their amountPerExecution in one router swap,
// on the pool chosen at execution time,
// and adds the output per unit of input to accX128.
type Group struct {
	id       string
	tokenIn  string
	tokenOut string
	interval int64

	round           uint64     // number of executed rounds
	rate            int64      // input sold in the next round
	accX128         *u256.Uint // cumulative output per unit of input, Q128
	nextExecutionAt int64      // earliest unix time of the next round
	lastExecutedAt  int64      // unix time of the last round, 0 if none
	lastPoolPath    string     // pool used by the last round, "" if none

	activeOrders   int64
	totalAmountIn  *u256.Uint // statistics only
	totalAmountOut *u256.Uint // statistics only

	roundMarks *bptree.BPTree // EncodeUint64(round) -> *RoundMark
}

// NewGroup creates an empty group whose first round is due at nextExecutionAt.
func NewGroup(id string, tokenIn string, tokenOut string, interval int64, nextExecutionAt int64) *Group {
	return &Group{
		id:              id,
		tokenIn:         tokenIn,
		tokenOut:        tokenOut,
		interval:        interval,
		round:           0,
		rate:            0,
		accX128:         u256.Zero(),
		nextExecutionAt: nextExecutionAt,
		lastExecutedAt:  0,
		totalAmountIn:   u256.Zero(),
		totalAmountOut:  u256.Zero(),
		roundMarks:      bptree.NewBPTreeN(DefaultBPTreeFanout),
	}
}

func (g *Group) ID() string                     { return g.id }
func (g *Group) TokenIn() string                { return g.tokenIn }
func (g *Group) TokenOut() string               { return g.tokenOut }
func (g *Group) Interval() int64                { return g.interval }
func (g *Group) Round() uint64                  { return g.round }
func (g *Group) Rate() int64                    { return g.rate }
func (g *Group) AccX128() *u256.Uint            { return g.accX128.Clone() }
func (g *Group) NextExecutionAt() int64         { return g.nextExecutionAt }
func (g *Group) LastExecutedAt() int64          { return g.lastExecutedAt }
func (g *Group) LastPoolPath() string           { return g.lastPoolPath }
func (g *Group) SetLastPoolPath(v string)       { g.lastPoolPath = v }
func (g *Group) ActiveOrders() int64            { return g.activeOrders }
func (g *Group) TotalAmountIn() *u256.Uint      { return g.totalAmountIn.Clone() }
func (g *Group) TotalAmountOut() *u256.Uint     { return g.totalAmountOut.Clone() }
func (g *Group) SetRound(v uint64)              { g.round = v }
func (g *Group) SetRate(v int64)                { g.rate = v }
func (g *Group) SetAccX128(v *u256.Uint)        { g.accX128.Set(v) }
func (g *Group) SetNextExecutionAt(v int64)     { g.nextExecutionAt = v }
func (g *Group) SetLastExecutedAt(v int64)      { g.lastExecutedAt = v }
func (g *Group) SetActiveOrders(v int64)        { g.activeOrders = v }
func (g *Group) SetTotalAmountIn(v *u256.Uint)  { g.totalAmountIn.Set(v) }
func (g *Group) SetTotalAmountOut(v *u256.Uint) { g.totalAmountOut.Set(v) }
func (g *Group) RoundMarkCount() int            { return g.roundMarks.Size() }

// GetRoundMark returns the mark of a round, or nil when no order ends there.
func (g *Group) GetRoundMark(round uint64) *RoundMark {
	value := g.roundMarks.Get(RoundKey(round))
	if value == nil {
		return nil
	}

	return value.(*RoundMark)
}

// GetOrCreateRoundMark returns the mark of a round, creating it if missing.
func (g *Group) GetOrCreateRoundMark(round uint64) *RoundMark {
	mark := g.GetRoundMark(round)
	if mark != nil {
		return mark
	}

	// Allocate the snapshot slot now, while creating the first order
	// ending here, so that order's creator pays its storage deposit
	// instead of the keeper who later executes the round.
	mark = &RoundMark{endingRate: 0, refCount: 0, executed: false, accX128: u256.Zero()}
	g.roundMarks.Set(RoundKey(round), mark)

	return mark
}

func (g *Group) RemoveRoundMark(round uint64) {
	g.roundMarks.Remove(RoundKey(round))
}

// RoundMark tracks the orders whose last round is the mark's round.
//
// When the round executes, endingRate leaves the group rate,
// and accX128 snapshots the accumulator,
// so finished orders settle without per-round history.
// The mark is removed once refCount, the number of unfinalized orders
// ending at the round, reaches zero.
type RoundMark struct {
	endingRate int64
	refCount   int64
	executed   bool
	accX128    *u256.Uint // valid once executed
}

func (m *RoundMark) EndingRate() int64     { return m.endingRate }
func (m *RoundMark) RefCount() int64       { return m.refCount }
func (m *RoundMark) IsExecuted() bool      { return m.executed }
func (m *RoundMark) SetEndingRate(v int64) { m.endingRate = v }
func (m *RoundMark) SetRefCount(v int64)   { m.refCount = v }

// SnapshotAccX128 records the accumulator right after the round executes.
// It writes into the existing slot, so no new object is stored.
func (m *RoundMark) SnapshotAccX128(v *u256.Uint) {
	m.accX128.Set(v)
	m.executed = true
}

// AccX128 returns the accumulator snapshot, or nil before the round executes.
func (m *RoundMark) AccX128() *u256.Uint {
	if !m.executed {
		return nil
	}

	return m.accX128.Clone()
}
