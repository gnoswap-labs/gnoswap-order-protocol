package dca

import (
	bptree "gno.land/p/nt/bptree/v0"
)

// ExecutionLog is an order's record of one of its rounds: the round and the
// input the order sells in it. The round's swap result is in the
// DCAGroupExecuted event, and accounting uses the group accumulator.
//
// AllocateExecutionLogs stores one log per round of an order in the realm's
// executionLogs tree, keyed by ExecutionLogKey, so the order owner pays their
// storage deposit up front; ExecuteGroup writes none. Once a round executes,
// anyone may release the order's log of it through Claim or
// ClaimGroupOrders, and a finished order releases every log; the freed
// deposit, a fixed amount per order and round, is refunded to the
// transaction signer. Each log is its own object, so releasing it frees
// more than its tree entry.
type ExecutionLog struct {
	round    uint64
	amountIn int64 // input the order sells in the round, its amountPerExecution
}

func (l *ExecutionLog) Round() uint64   { return l.round }
func (l *ExecutionLog) AmountIn() int64 { return l.amountIn }

// Clone returns a copy of the log.
func (l *ExecutionLog) Clone() *ExecutionLog {
	return &ExecutionLog{round: l.round, amountIn: l.amountIn}
}

// AllocateExecutionLogs stores one log per round of the order
// and returns how many were stored.
func AllocateExecutionLogs(executionLogs *bptree.BPTree, order *Order) int64 {
	for round := order.releasedRound + 1; round <= order.endRound; round++ {
		executionLogs.Set(ExecutionLogKey(order.id, round), &ExecutionLog{round: round, amountIn: order.amountPerExecution})
	}

	return order.ExecutionLogCount()
}

// ReleaseExecutionLogs removes the order's logs of rounds up to
// executedRound, the group round, and returns how many were released.
func ReleaseExecutionLogs(executionLogs *bptree.BPTree, order *Order, executedRound uint64) int64 {
	if executedRound > order.endRound {
		executedRound = order.endRound
	}

	releasedCount := int64(0)

	for order.releasedRound < executedRound {
		order.releasedRound++
		executionLogs.Remove(ExecutionLogKey(order.id, order.releasedRound))

		releasedCount++
	}

	return releasedCount
}

// ReleaseAllExecutionLogs removes every log of the order, executed or not,
// and returns how many were released.
func ReleaseAllExecutionLogs(executionLogs *bptree.BPTree, order *Order) int64 {
	return ReleaseExecutionLogs(executionLogs, order, order.endRound)
}

// ExecutionLogs returns copies of up to count of the order's unreleased
// logs, oldest first.
func ExecutionLogs(executionLogs *bptree.BPTree, order *Order, count int) []*ExecutionLog {
	logs := []*ExecutionLog{}
	if count <= 0 {
		return logs
	}

	prefix := ExecutionLogPrefix(order.id)
	executionLogs.Iterate(prefix, PrefixEnd(prefix), func(_ string, value any) bool {
		logs = append(logs, value.(*ExecutionLog).Clone())
		return len(logs) >= count
	})

	return logs
}

// ExecutionLogCount returns the number of the order's unreleased logs.
// Logs cover consecutive rounds, so no lookup is needed.
func (o *Order) ExecutionLogCount() int64 {
	return int64(o.endRound - o.releasedRound)
}
