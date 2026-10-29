package dca

import (
	"math"
	"strings"
	"testing"

	"gno.land/p/gnoswap/utils/v1"
	bptree "gno.land/p/nt/bptree/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

// newTestOrderOfRounds returns an order of executionCount rounds of 100 that
// joins the test group at round 5, so its rounds start at 6, and the tree
// holding its logs.
func newTestOrderOfRounds(executionCount int64) (*bptree.BPTree, *Order) {
	group, _ := newTestOrder()

	executionLogs := bptree.NewBPTreeN(16)
	order := mustNewOrder(1, group, 100, executionCount)
	AllocateExecutionLogs(executionLogs, order)

	return executionLogs, order
}

// newTestOrderWithLogs returns the test order (rounds 6-8, one log)
// with its logs allocated, and the tree holding them.
func newTestOrderWithLogs() (*bptree.BPTree, *Order) {
	return newTestOrderOfRounds(3)
}

// executionLogRounds joins the rounds of an order's unreleased logs,
// formatted as "first-last".
func executionLogRounds(executionLogs *bptree.BPTree, o *Order) string {
	rounds := []string{}
	for _, executionLog := range ExecutionLogs(executionLogs, o, 100) {
		rounds = append(rounds, utils.FormatUint(executionLog.FirstRound())+"-"+utils.FormatUint(executionLog.LastRound()))
	}

	return strings.Join(rounds, ",")
}

func TestAllocateExecutionLogs(t *testing.T) {
	tests := []struct {
		name           string
		executionCount int64
		expectedCount  int64
		expectedRounds string
	}{
		{name: "one round", executionCount: 1, expectedCount: 1, expectedRounds: "6-6"},
		{name: "two rounds share a log", executionCount: 2, expectedCount: 1, expectedRounds: "6-7"},
		{name: "a full log", executionCount: 3, expectedCount: 1, expectedRounds: "6-8"},
		{name: "one round past a full log", executionCount: 4, expectedCount: 2, expectedRounds: "6-8,9-9"},
		{name: "two full logs", executionCount: 6, expectedCount: 2, expectedRounds: "6-8,9-11"},
		{name: "two full logs and a partial one", executionCount: 8, expectedCount: 3, expectedRounds: "6-8,9-11,12-13"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionLogs := bptree.NewBPTreeN(16)
			group, _ := newTestOrder()
			order := mustNewOrder(1, group, 100, tt.executionCount)

			uassert.Equal(t, tt.expectedCount, AllocateExecutionLogs(executionLogs, order))
			uassert.Equal(t, tt.expectedRounds, executionLogRounds(executionLogs, order))
			uassert.Equal(t, tt.expectedCount, order.ExecutionLogCount())
			uassert.Equal(t, int(tt.expectedCount), executionLogs.Size())

			for _, executionLog := range ExecutionLogs(executionLogs, order, 100) {
				uassert.Equal(t, int64(100), executionLog.AmountIn())
			}
		})
	}
}

func TestAllocateExecutionLogsEdgeCases(t *testing.T) {
	tests := []struct {
		name           string
		executionCount int64
		releasedRound  uint64 // set before allocating; 0 keeps the start round
		allocateTwice  bool
		expectedCount  int64
		expectedRounds string
	}{
		{name: "allocating twice overwrites the same logs", executionCount: 4, allocateTwice: true, expectedCount: 2, expectedRounds: "6-8,9-9"},
		{name: "starts after the released round", executionCount: 6, releasedRound: 8, expectedCount: 1, expectedRounds: "9-11"},
		{name: "nothing left after the last round", executionCount: 3, releasedRound: 8, expectedCount: 0, expectedRounds: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionLogs := bptree.NewBPTreeN(16)
			group, _ := newTestOrder()
			order := mustNewOrder(1, group, 100, tt.executionCount)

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

func TestExecutionLogsOfOrdersAreSeparate(t *testing.T) {
	executionLogs, order := newTestOrderWithLogs()
	group, _ := newTestOrder()
	other := mustNewOrder(2, group, 50, 2) // rounds 6-7
	AllocateExecutionLogs(executionLogs, other)

	ReleaseAllExecutionLogs(executionLogs, other)

	uassert.Equal(t, "6-8", executionLogRounds(executionLogs, order))
	uassert.Equal(t, "", executionLogRounds(executionLogs, other))
}

func TestReleaseExecutionLogs(t *testing.T) {
	// An order of 7 rounds, 6-12, has the logs 6-8, 9-11, and 12-12.
	tests := []struct {
		name           string
		executedRounds []uint64 // successive releases
		expectedCounts []int64
		expectedRounds string
		expectedLeft   int64
	}{
		{name: "before the first round", executedRounds: []uint64{5}, expectedCounts: []int64{0}, expectedRounds: "6-8,9-11,12-12", expectedLeft: 3},
		{name: "round zero", executedRounds: []uint64{0}, expectedCounts: []int64{0}, expectedRounds: "6-8,9-11,12-12", expectedLeft: 3},
		{name: "a log with rounds still to run stays", executedRounds: []uint64{7}, expectedCounts: []int64{0}, expectedRounds: "6-8,9-11,12-12", expectedLeft: 3},
		{name: "a log whose rounds all ran", executedRounds: []uint64{8}, expectedCounts: []int64{1}, expectedRounds: "9-11,12-12", expectedLeft: 2},
		{name: "several logs at once", executedRounds: []uint64{11}, expectedCounts: []int64{2}, expectedRounds: "12-12", expectedLeft: 1},
		{name: "every log at the last round", executedRounds: []uint64{12}, expectedCounts: []int64{3}, expectedRounds: "", expectedLeft: 0},
		{name: "rounds after the order are capped", executedRounds: []uint64{20}, expectedCounts: []int64{3}, expectedRounds: "", expectedLeft: 0},
		{name: "the uint64 limit is capped", executedRounds: []uint64{math.MaxUint64}, expectedCounts: []int64{3}, expectedRounds: "", expectedLeft: 0},
		{name: "released logs release nothing", executedRounds: []uint64{8, 8}, expectedCounts: []int64{1, 0}, expectedRounds: "9-11,12-12", expectedLeft: 2},
		{name: "a lower round after a release", executedRounds: []uint64{11, 8}, expectedCounts: []int64{2, 0}, expectedRounds: "12-12", expectedLeft: 1},
		{name: "successive releases", executedRounds: []uint64{8, 12}, expectedCounts: []int64{1, 2}, expectedRounds: "", expectedLeft: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionLogs, order := newTestOrderOfRounds(7)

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
	tests := []struct {
		name          string
		releasedFirst uint64 // executed round released before; 0 for none
		expectedCount int64
	}{
		{name: "every log of an unexecuted order", expectedCount: 3},
		{name: "the logs left after a release", releasedFirst: 8, expectedCount: 2},
		{name: "a partly executed log", releasedFirst: 10, expectedCount: 2},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			executionLogs, order := newTestOrderOfRounds(7)
			if tt.releasedFirst != 0 {
				ReleaseExecutionLogs(executionLogs, order, tt.releasedFirst)
			}

			uassert.Equal(t, tt.expectedCount, ReleaseAllExecutionLogs(executionLogs, order))
			uassert.Equal(t, 0, executionLogs.Size())
			uassert.Equal(t, int64(0), order.ExecutionLogCount())
			uassert.Equal(t, int64(0), ReleaseExecutionLogs(executionLogs, order, 12))
			uassert.Equal(t, int64(0), ReleaseAllExecutionLogs(executionLogs, order))
		})
	}
}

func TestExecutionLogsPaging(t *testing.T) {
	executionLogs, order := newTestOrderOfRounds(7)

	tests := []struct {
		name     string
		count    int
		expected string
	}{
		{name: "first page", count: 2, expected: "6-8,9-11"},
		{name: "exact count", count: 3, expected: "6-8,9-11,12-12"},
		{name: "more than stored", count: 10, expected: "6-8,9-11,12-12"},
		{name: "one", count: 1, expected: "6-8"},
		{name: "zero count", count: 0, expected: ""},
		{name: "negative count", count: -1, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			rounds := []string{}
			for _, executionLog := range ExecutionLogs(executionLogs, order, tt.count) {
				rounds = append(rounds, utils.FormatUint(executionLog.FirstRound())+"-"+utils.FormatUint(executionLog.LastRound()))
			}

			uassert.Equal(t, tt.expected, strings.Join(rounds, ","))
		})
	}
}

func TestExecutionLogsReturnsCopies(t *testing.T) {
	executionLogs, order := newTestOrderWithLogs()

	ExecutionLogs(executionLogs, order, 1)[0].lastRound = 99

	uassert.Equal(t, "6-8", executionLogRounds(executionLogs, order))
}

func TestExecutionLogRoundCount(t *testing.T) {
	tests := []struct {
		name     string
		log      ExecutionLog
		expected uint64
	}{
		{name: "single round", log: ExecutionLog{firstRound: 6, lastRound: 6}, expected: 1},
		{name: "full log", log: ExecutionLog{firstRound: 6, lastRound: 8}, expected: ExecutionLogRoundCount},
		{name: "at the uint64 limit", log: ExecutionLog{firstRound: math.MaxUint64, lastRound: math.MaxUint64}, expected: 1},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.log.RoundCount())
		})
	}
}

func TestLastRoundOfLog(t *testing.T) {
	tests := []struct {
		name       string
		firstRound uint64
		endRound   uint64
		expected   uint64
	}{
		{name: "full log", firstRound: 6, endRound: 20, expected: 8},
		{name: "ends exactly at the end round", firstRound: 6, endRound: 8, expected: 8},
		{name: "cut at the end round", firstRound: 6, endRound: 7, expected: 7},
		{name: "single round", firstRound: 6, endRound: 6, expected: 6},
		{name: "near the uint64 limit", firstRound: math.MaxUint64 - 1, endRound: math.MaxUint64, expected: math.MaxUint64},
		{name: "full log ending at the uint64 limit", firstRound: math.MaxUint64 - 2, endRound: math.MaxUint64, expected: math.MaxUint64},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, lastRoundOfLog(tt.firstRound, tt.endRound))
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
