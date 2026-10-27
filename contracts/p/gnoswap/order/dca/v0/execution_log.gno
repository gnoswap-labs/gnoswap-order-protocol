package dca

// ExecutionLog records the result of one group round:
// what the swap sold and received, and the execution and protocol fees
// it paid.
// It is read through getters only; accounting uses the group accumulator.
//
// CreateOrder allocates the logs of the rounds its order adds to the group,
// so the order owner pays their storage deposit up front. ExecuteGroup fills
// the round's log in place, so the keeper stores no new object. Claim and
// ClaimGroupOrders release every executed log at once; the freed deposit,
// a fixed amount per round, is refunded to the transaction signer.
//
// A group keeps its logs as a singly linked list in round order:
//
//	first -> ... -> next -> ... -> last
//	executed        unexecuted
//
// so recording a round, releasing every executed log, and releasing all logs
// each take one pointer update; the VM frees the unlinked logs together.
type ExecutionLog struct {
	round              uint64
	executed           bool
	executionTimestamp int64
	poolFee            uint32 // fee tier of the pool the round traded on
	executedAmountIn   int64  // input taken from the orders
	executionFeeAmount int64  // part of executedAmountIn paid to the executor
	swapAmountOut      int64  // router output, after the router fee
	protocolFeeAmount  int64  // protocol fee deducted from swapAmountOut
	executedAmountOut  int64  // output credited to the orders

	next *ExecutionLog
}

func newExecutionLog(round uint64) *ExecutionLog {
	return &ExecutionLog{round: round}
}

// Clone returns a copy of the log without its link.
func (l *ExecutionLog) Clone() *ExecutionLog {
	return &ExecutionLog{
		round:              l.round,
		executed:           l.executed,
		executionTimestamp: l.executionTimestamp,
		poolFee:            l.poolFee,
		executedAmountIn:   l.executedAmountIn,
		executionFeeAmount: l.executionFeeAmount,
		swapAmountOut:      l.swapAmountOut,
		protocolFeeAmount:  l.protocolFeeAmount,
		executedAmountOut:  l.executedAmountOut,
	}
}

func (l *ExecutionLog) Round() uint64             { return l.round }
func (l *ExecutionLog) IsExecuted() bool          { return l.executed }
func (l *ExecutionLog) ExecutionTimestamp() int64 { return l.executionTimestamp }
func (l *ExecutionLog) PoolFee() uint32           { return l.poolFee }
func (l *ExecutionLog) ExecutedAmountIn() int64   { return l.executedAmountIn }
func (l *ExecutionLog) ExecutionFeeAmount() int64 { return l.executionFeeAmount }
func (l *ExecutionLog) SwapAmountOut() int64      { return l.swapAmountOut }
func (l *ExecutionLog) ProtocolFeeAmount() int64  { return l.protocolFeeAmount }
func (l *ExecutionLog) ExecutedAmountOut() int64  { return l.executedAmountOut }

// ExecutionResult is the outcome of one round, recorded in its ExecutionLog.
type ExecutionResult struct {
	ExecutionTimestamp int64
	PoolFee            uint32
	ExecutedAmountIn   int64
	ExecutionFeeAmount int64
	SwapAmountOut      int64
	ProtocolFeeAmount  int64
	ExecutedAmountOut  int64
}

func (l *ExecutionLog) record(result ExecutionResult) {
	l.executed = true
	l.executionTimestamp = result.ExecutionTimestamp
	l.poolFee = result.PoolFee
	l.executedAmountIn = result.ExecutedAmountIn
	l.executionFeeAmount = result.ExecutionFeeAmount
	l.swapAmountOut = result.SwapAmountOut
	l.protocolFeeAmount = result.ProtocolFeeAmount
	l.executedAmountOut = result.ExecutedAmountOut
}

// AllocateExecutionLogs appends unexecuted logs so every round up to
// endRound has one, and returns how many were allocated.
// Rounds already covered allocate nothing, so orders sharing rounds
// pay for each log once.
func (g *Group) AllocateExecutionLogs(endRound uint64) int64 {
	// Logs never lag the group round while orders are active.
	// If they do (every order left), start a fresh list at the next round.
	if g.lastExecutionLog != nil && g.lastExecutionLog.round < g.round {
		g.ReleaseAllExecutionLogs()
	}

	startRound := g.round + 1
	if g.lastExecutionLog != nil {
		startRound = g.lastExecutionLog.round + 1
	}

	allocatedCount := int64(0)
	for round := startRound; round <= endRound; round++ {
		executionLog := newExecutionLog(round)
		if g.lastExecutionLog == nil {
			g.firstExecutionLog = executionLog
		} else {
			g.lastExecutionLog.next = executionLog
		}
		g.lastExecutionLog = executionLog

		if g.nextExecutionLog == nil {
			g.nextExecutionLog = executionLog
		}

		allocatedCount++
	}

	return allocatedCount
}

// RecordExecutionLog fills the log of round, the next unexecuted one,
// and reports whether it existed.
func (g *Group) RecordExecutionLog(round uint64, result ExecutionResult) bool {
	executionLog := g.nextExecutionLog
	if executionLog == nil || executionLog.round != round {
		return false
	}

	executionLog.record(result)
	g.nextExecutionLog = executionLog.next

	return true
}

// ReleaseExecutedLogs unlinks every executed log at once
// and returns how many were released.
func (g *Group) ReleaseExecutedLogs() int64 {
	if g.firstExecutionLog == nil || g.firstExecutionLog == g.nextExecutionLog {
		return 0
	}

	if g.nextExecutionLog == nil {
		return g.ReleaseAllExecutionLogs()
	}

	releasedCount := int64(g.nextExecutionLog.round - g.firstExecutionLog.round)
	g.firstExecutionLog = g.nextExecutionLog

	return releasedCount
}

// ReleaseAllExecutionLogs unlinks every log, executed or not,
// and returns how many were released.
func (g *Group) ReleaseAllExecutionLogs() int64 {
	releasedCount := g.ExecutionLogCount()

	g.firstExecutionLog = nil
	g.nextExecutionLog = nil
	g.lastExecutionLog = nil

	return releasedCount
}

// ExecutionLogCount returns the number of logs not yet released.
// Logs cover consecutive rounds, so no traversal is needed.
func (g *Group) ExecutionLogCount() int64 {
	if g.firstExecutionLog == nil {
		return 0
	}

	return int64(g.lastExecutionLog.round-g.firstExecutionLog.round) + 1
}

// ExecutionLogs returns copies of up to count logs, oldest first.
func (g *Group) ExecutionLogs(count int) []*ExecutionLog {
	executionLogs := []*ExecutionLog{}
	for executionLog := g.firstExecutionLog; executionLog != nil && len(executionLogs) < count; executionLog = executionLog.next {
		executionLogs = append(executionLogs, executionLog.Clone())
	}

	return executionLogs
}
