package dca

import (
	"strings"
	"testing"

	"gno.land/p/gnoswap/utils/v1"
	bptree "gno.land/p/nt/bptree/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

// newTestOrderWithLogs returns the test order (rounds 6-8 of 100)
// with its logs allocated, and the tree holding them.
func newTestOrderWithLogs() (*bptree.BPTree, *Order) {
	executionLogs := bptree.NewBPTreeN(16)
	_, order := newTestOrder()
	AllocateExecutionLogs(executionLogs, order)

	return executionLogs, order
}

// executionLogRounds joins the rounds of an order's unreleased logs.
func executionLogRounds(executionLogs *bptree.BPTree, o *Order) string {
	rounds := []string{}
	for _, executionLog := range ExecutionLogs(executionLogs, o, 100) {
		rounds = append(rounds, utils.FormatUint(executionLog.Round()))
	}

	return strings.Join(rounds, ",")
}

func TestAllocateExecutionLogs(t *testing.T) {
	executionLogs := bptree.NewBPTreeN(16)
	_, order := newTestOrder()

	uassert.Equal(t, int64(3), AllocateExecutionLogs(executionLogs, order))
	uassert.Equal(t, "6,7,8", executionLogRounds(executionLogs, order))
	uassert.Equal(t, int64(3), order.ExecutionLogCount())
	uassert.Equal(t, 3, executionLogs.Size())

	for _, executionLog := range ExecutionLogs(executionLogs, order, 100) {
		uassert.Equal(t, int64(100), executionLog.AmountIn())
	}
}

func TestAllocateExecutionLogsEdgeCases(t *testing.T) {
	tests := []struct {
		name           string
		executionCount int64
		allocateTwice  bool
		releasedRound  uint64 // 0 keeps the order's start round
		expectedCount  int64
		expectedRounds string
	}{
		{name: "order without rounds", executionCount: 0, expectedCount: 0, expectedRounds: ""},
		{name: "single round", executionCount: 1, expectedCount: 1, expectedRounds: "6"},
		{name: "allocating twice overwrites the same logs", executionCount: 2, allocateTwice: true, expectedCount: 2, expectedRounds: "6,7"},
		{name: "starts after the released round", executionCount: 3, releasedRound: 6, expectedCount: 2, expectedRounds: "7,8"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionLogs := bptree.NewBPTreeN(16)
			group, _ := newTestOrder()

			order := NewOrder(1, testOwner, group, 100, tt.executionCount, 1_234, 10)
			if tt.releasedRound != 0 {
				order.releasedRound = tt.releasedRound
			}

			count := AllocateExecutionLogs(executionLogs, order)
			if tt.allocateTwice {
				count = AllocateExecutionLogs(executionLogs, order)
			}

			uassert.Equal(t, tt.expectedCount, count)
			uassert.Equal(t, tt.expectedRounds, executionLogRounds(executionLogs, order))
			uassert.Equal(t, int(tt.expectedCount), executionLogs.Size())
		})
	}
}

func TestExecutionLogClone(t *testing.T) {
	executionLog := &ExecutionLog{round: 3, amountIn: 100}

	clone := executionLog.Clone()
	uassert.Equal(t, uint64(3), clone.Round())
	uassert.Equal(t, int64(100), clone.AmountIn())

	clone.round = 9
	clone.amountIn = 9

	uassert.Equal(t, uint64(3), executionLog.Round())
	uassert.Equal(t, int64(100), executionLog.AmountIn())
}

func TestExecutionLogsOfOrdersAreSeparate(t *testing.T) {
	executionLogs, order := newTestOrderWithLogs()
	group, _ := newTestOrder()
	other := NewOrder(2, testOwner, group, 50, 2, 1_234, 10) // rounds 6-7
	AllocateExecutionLogs(executionLogs, other)

	ReleaseAllExecutionLogs(executionLogs, other)

	uassert.Equal(t, "6,7,8", executionLogRounds(executionLogs, order))
	uassert.Equal(t, "", executionLogRounds(executionLogs, other))
}

func TestReleaseExecutionLogs(t *testing.T) {
	tests := []struct {
		name           string
		executedRounds []uint64 // successive releases
		expectedCounts []int64
		expectedRounds string
		expectedLeft   int64
	}{
		{name: "before the first round", executedRounds: []uint64{5}, expectedCounts: []int64{0}, expectedRounds: "6,7,8", expectedLeft: 3},
		{name: "one executed round", executedRounds: []uint64{6}, expectedCounts: []int64{1}, expectedRounds: "7,8", expectedLeft: 2},
		{name: "several rounds at once", executedRounds: []uint64{7}, expectedCounts: []int64{2}, expectedRounds: "8", expectedLeft: 1},
		{name: "rounds after the order are capped", executedRounds: []uint64{20}, expectedCounts: []int64{3}, expectedRounds: "", expectedLeft: 0},
		{name: "released rounds release nothing", executedRounds: []uint64{6, 6}, expectedCounts: []int64{1, 0}, expectedRounds: "7,8", expectedLeft: 2},
		{name: "successive releases", executedRounds: []uint64{6, 8}, expectedCounts: []int64{1, 2}, expectedRounds: "", expectedLeft: 0},
		{name: "a lower round after a release releases nothing", executedRounds: []uint64{7, 6}, expectedCounts: []int64{2, 0}, expectedRounds: "8", expectedLeft: 1},
		{name: "round zero releases nothing", executedRounds: []uint64{0}, expectedCounts: []int64{0}, expectedRounds: "6,7,8", expectedLeft: 3},
		{name: "the uint64 limit is capped", executedRounds: []uint64{^uint64(0)}, expectedCounts: []int64{3}, expectedRounds: "", expectedLeft: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionLogs, order := newTestOrderWithLogs()

			for i, executedRound := range tt.executedRounds {
				uassert.Equal(t, tt.expectedCounts[i], ReleaseExecutionLogs(executionLogs, order, executedRound))
			}

			uassert.Equal(t, tt.expectedRounds, executionLogRounds(executionLogs, order))
			uassert.Equal(t, tt.expectedLeft, order.ExecutionLogCount())
			uassert.Equal(t, int(tt.expectedLeft), executionLogs.Size())
		})
	}
}

func TestReleaseAllExecutionLogs(t *testing.T) {
	executionLogs, order := newTestOrderWithLogs()
	ReleaseExecutionLogs(executionLogs, order, 6)

	uassert.Equal(t, int64(2), ReleaseAllExecutionLogs(executionLogs, order))
	uassert.Equal(t, 0, executionLogs.Size())
	uassert.Equal(t, int64(0), order.ExecutionLogCount())
	uassert.Equal(t, int64(0), ReleaseExecutionLogs(executionLogs, order, 8))
	uassert.Equal(t, int64(0), ReleaseAllExecutionLogs(executionLogs, order))
}

func TestExecutionLogsReturnsCopies(t *testing.T) {
	executionLogs, order := newTestOrderWithLogs()

	tests := []struct {
		name     string
		count    int
		expected string
	}{
		{name: "first page", count: 2, expected: "6,7"},
		{name: "more than stored", count: 10, expected: "6,7,8"},
		{name: "zero count", count: 0, expected: ""},
		{name: "negative count", count: -1, expected: ""},
		{name: "exact count", count: 3, expected: "6,7,8"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			rounds := []string{}
			for _, executionLog := range ExecutionLogs(executionLogs, order, tt.count) {
				rounds = append(rounds, utils.FormatUint(executionLog.Round()))
			}

			uassert.Equal(t, tt.expected, strings.Join(rounds, ","))
		})
	}

	ExecutionLogs(executionLogs, order, 1)[0].round = 99
	uassert.Equal(t, "6,7,8", executionLogRounds(executionLogs, order))
}

func TestCloneKeepsExecutionLogCount(t *testing.T) {
	executionLogs, order := newTestOrderWithLogs()
	ReleaseExecutionLogs(executionLogs, order, 6)

	uassert.Equal(t, int64(2), order.Clone().ExecutionLogCount())
}
