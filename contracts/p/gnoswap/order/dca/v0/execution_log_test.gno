package dca

import (
	"strings"
	"testing"

	"gno.land/p/gnoswap/utils/v1"
	uassert "gno.land/p/nt/uassert/v0"
)

func testExecutionResult(amountIn int64) ExecutionResult {
	return ExecutionResult{
		ExecutionTimestamp: 1_000,
		PoolFee:            500,
		ExecutedAmountIn:   amountIn,
		ExecutionFeeAmount: 2,
		SwapAmountOut:      amountIn - 3,
		ProtocolFeeAmount:  1,
		ExecutedAmountOut:  amountIn - 4,
	}
}

// executionLogRounds returns the rounds of a group's logs and whether each
// executed, formatted as "round:executed".
func executionLogRounds(g *Group) []string {
	rounds := []string{}
	for _, executionLog := range g.ExecutionLogs(100) {
		executed := "n"
		if executionLog.IsExecuted() {
			executed = "y"
		}
		rounds = append(rounds, utils.FormatUint(executionLog.Round())+":"+executed)
	}

	return rounds
}

func TestAllocateExecutionLogs(t *testing.T) {
	tests := []struct {
		name               string
		endRounds          []uint64
		expectedAllocated  []int64
		expectedLogCount   int64
		expectedFirstRound uint64
	}{
		{name: "one order", endRounds: []uint64{3}, expectedAllocated: []int64{3}, expectedLogCount: 3, expectedFirstRound: 1},
		{name: "covered rounds are shared", endRounds: []uint64{3, 2}, expectedAllocated: []int64{3, 0}, expectedLogCount: 3, expectedFirstRound: 1},
		{name: "a longer order extends the list", endRounds: []uint64{2, 5}, expectedAllocated: []int64{2, 3}, expectedLogCount: 5, expectedFirstRound: 1},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()

			for i, endRound := range tt.endRounds {
				uassert.Equal(t, tt.expectedAllocated[i], group.AllocateExecutionLogs(endRound))
			}

			uassert.Equal(t, tt.expectedLogCount, group.ExecutionLogCount())
			uassert.Equal(t, tt.expectedFirstRound, group.ExecutionLogs(1)[0].Round())
		})
	}
}

func TestRecordAndReleaseExecutionLogs(t *testing.T) {
	group := newTestGroup()
	group.AllocateExecutionLogs(3)

	// Rounds run in order; a round without the next log records nothing.
	uassert.False(t, group.RecordExecutionLog(2, testExecutionResult(100)))
	uassert.True(t, group.RecordExecutionLog(1, testExecutionResult(100)))
	uassert.True(t, group.RecordExecutionLog(2, testExecutionResult(200)))

	recorded := group.ExecutionLogs(1)[0]
	uassert.Equal(t, int64(1_000), recorded.ExecutionTimestamp())
	uassert.Equal(t, uint32(500), recorded.PoolFee())
	uassert.Equal(t, int64(100), recorded.ExecutedAmountIn())
	uassert.Equal(t, int64(2), recorded.ExecutionFeeAmount())
	uassert.Equal(t, int64(97), recorded.SwapAmountOut())
	uassert.Equal(t, int64(1), recorded.ProtocolFeeAmount())
	uassert.Equal(t, int64(96), recorded.ExecutedAmountOut())
	uassert.Equal(t, "1:y,2:y,3:n", strings.Join(executionLogRounds(group), ","))

	// Every executed log goes in one release.
	uassert.Equal(t, int64(2), group.ReleaseExecutedLogs())
	uassert.Equal(t, int64(0), group.ReleaseExecutedLogs())
	uassert.Equal(t, "3:n", strings.Join(executionLogRounds(group), ","))

	// The last round executes and releases with the list emptied.
	uassert.True(t, group.RecordExecutionLog(3, testExecutionResult(300)))
	uassert.Equal(t, int64(1), group.ReleaseExecutedLogs())
	uassert.Equal(t, int64(0), group.ExecutionLogCount())
}

func TestReleaseAllExecutionLogs(t *testing.T) {
	tests := []struct {
		name             string
		executedRounds   uint64
		expectedReleased int64
	}{
		{name: "nothing executed", executedRounds: 0, expectedReleased: 4},
		{name: "partly executed", executedRounds: 2, expectedReleased: 4},
		{name: "empty list", executedRounds: 0, expectedReleased: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup()
			if tt.expectedReleased > 0 {
				group.AllocateExecutionLogs(4)
			}
			for round := uint64(1); round <= tt.executedRounds; round++ {
				group.RecordExecutionLog(round, testExecutionResult(100))
			}

			uassert.Equal(t, tt.expectedReleased, group.ReleaseAllExecutionLogs())
			uassert.Equal(t, int64(0), group.ExecutionLogCount())
			uassert.Equal(t, 0, len(group.ExecutionLogs(10)))
		})
	}
}

func TestAllocateExecutionLogsAfterLag(t *testing.T) {
	// The group advanced past every log (all orders left): a new order
	// starts a fresh list at the next round instead of extending stale logs.
	group := newTestGroup()
	group.AllocateExecutionLogs(1)
	group.SetRound(5)

	uassert.Equal(t, int64(2), group.AllocateExecutionLogs(7))
	uassert.Equal(t, "6:n,7:n", strings.Join(executionLogRounds(group), ","))
}

func TestExecutionLogsReturnCopies(t *testing.T) {
	group := newTestGroup()
	group.AllocateExecutionLogs(1)

	copied := group.ExecutionLogs(1)[0]
	copied.record(testExecutionResult(100))

	uassert.False(t, group.ExecutionLogs(1)[0].IsExecuted())
	uassert.Equal(t, 0, len(group.Clone().ExecutionLogs(10)))
}
