package dca

import (
	"math"
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestMakeGroupID(t *testing.T) {
	tests := []struct {
		name       string
		tokenIn    string
		tokenOut   string
		interval   int64
		slotOffset int64
		expected   string
	}{
		{name: "minute group", tokenIn: "a.A", tokenOut: "b.B", interval: testMinute, expected: "a.A:b.B:60:0"},
		{name: "reverse direction is another group", tokenIn: "b.B", tokenOut: "a.A", interval: testDay, expected: "b.B:a.A:86400:0"},
		{name: "slot offset is another group", tokenIn: "a.A", tokenOut: "b.B", interval: testDay, slotOffset: 9 * testHour, expected: "a.A:b.B:86400:32400"},
		{name: "last slot of a week", tokenIn: "a.A", tokenOut: "b.B", interval: 7 * testDay, slotOffset: 6 * testDay, expected: "a.A:b.B:604800:518400"},
		{name: "largest values", tokenIn: "a.A", tokenOut: "b.B", interval: math.MaxInt64, slotOffset: math.MaxInt64 - 1, expected: "a.A:b.B:9223372036854775807:9223372036854775806"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, MakeGroupID(tt.tokenIn, tt.tokenOut, tt.interval, tt.slotOffset))
		})
	}
}

func TestKeysSortNumerically(t *testing.T) {
	groupID := MakeGroupID("a.A", "b.B", testMinute, 0)

	tests := []struct {
		name   string
		lower  string
		higher string
	}{
		{name: "order keys", lower: OrderKey(9), higher: OrderKey(10)},
		{name: "order keys at the uint64 limit", lower: OrderKey(^uint64(0) - 1), higher: OrderKey(^uint64(0))},
		{name: "order keys across a byte boundary", lower: OrderKey(0xff), higher: OrderKey(0x100)},
		{name: "round keys", lower: RoundKey(255), higher: RoundKey(256)},
		{name: "schedule keys by time", lower: ScheduleKey(59, "z"), higher: ScheduleKey(60, "a")},
		{name: "schedule keys by group at the same time", lower: ScheduleKey(60, "a"), higher: ScheduleKey(60, "b")},
		{name: "schedule keys at the largest time", lower: ScheduleKey(math.MaxInt64-1, "z"), higher: ScheduleKey(math.MaxInt64, "a")},
		{name: "group order keys", lower: GroupOrderKey(groupID, 9), higher: GroupOrderKey(groupID, 10)},
		{name: "group order amount keys by fee rate first", lower: GroupOrderAmountKey(groupID, 15, math.MaxInt64, 9), higher: GroupOrderAmountKey(groupID, 16, 1, 1)},
		{name: "group order amount keys by amount at the same fee rate", lower: GroupOrderAmountKey(groupID, 15, 255, 9), higher: GroupOrderAmountKey(groupID, 15, 256, 1)},
		{name: "group order amount keys by id at the same amount", lower: GroupOrderAmountKey(groupID, 15, 100, 9), higher: GroupOrderAmountKey(groupID, 15, 100, 10)},
		{name: "execution log keys by round", lower: ExecutionLogKey(1, 255), higher: ExecutionLogKey(1, 256)},
		{name: "execution log keys by order first", lower: ExecutionLogKey(9, 1_000), higher: ExecutionLogKey(10, 1)},
		{name: "execution log keys at the round limit", lower: ExecutionLogKey(1, ^uint64(0)), higher: ExecutionLogKey(2, 0)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.True(t, tt.lower < tt.higher)
		})
	}
}

func TestOrderKeyPrefixRange(t *testing.T) {
	owner := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	groupID := MakeGroupID("a.A", "b.B", testMinute, 0)

	tests := []struct {
		name            string
		prefix          string
		key             string
		expectedInRange bool
	}{
		{name: "owner key of the first id", prefix: OwnerOrderPrefix(owner), key: OwnerOrderKey(owner, 1), expectedInRange: true},
		{name: "owner key of a large id", prefix: OwnerOrderPrefix(owner), key: OwnerOrderKey(owner, 1<<32), expectedInRange: true},
		{name: "owner key of the max id", prefix: OwnerOrderPrefix(owner), key: OwnerOrderKey(owner, ^uint64(0)), expectedInRange: true},
		{name: "group key of the first id", prefix: GroupOrderPrefix(groupID), key: GroupOrderKey(groupID, 1), expectedInRange: true},
		{name: "group key of the max id", prefix: GroupOrderPrefix(groupID), key: GroupOrderKey(groupID, ^uint64(0)), expectedInRange: true},
		{
			name:            "group amount key of the max amount and id",
			prefix:          GroupOrderPrefix(groupID),
			key:             GroupOrderAmountKey(groupID, MaxExecutionFeeRate, math.MaxInt64, ^uint64(0)),
			expectedInRange: true,
		},
		{
			name:            "fee rate key of the max amount and id",
			prefix:          GroupOrderFeeRatePrefix(groupID, 15),
			key:             GroupOrderAmountKey(groupID, 15, math.MaxInt64, ^uint64(0)),
			expectedInRange: true,
		},
		{
			name:            "fee rate key of the next rate",
			prefix:          GroupOrderFeeRatePrefix(groupID, 15),
			key:             GroupOrderAmountKey(groupID, 16, 1, 0),
			expectedInRange: false,
		},
		{
			name:            "fee rate key of the previous rate",
			prefix:          GroupOrderFeeRatePrefix(groupID, 15),
			key:             GroupOrderAmountKey(groupID, 14, math.MaxInt64, ^uint64(0)),
			expectedInRange: false,
		},
		{name: "execution log of the order", prefix: ExecutionLogPrefix(7), key: ExecutionLogKey(7, 1), expectedInRange: true},
		{name: "execution log of the max round", prefix: ExecutionLogPrefix(7), key: ExecutionLogKey(7, ^uint64(0)), expectedInRange: true},
		{name: "execution log of the next order", prefix: ExecutionLogPrefix(7), key: ExecutionLogKey(8, 0), expectedInRange: false},
		{name: "execution log of the previous order", prefix: ExecutionLogPrefix(7), key: ExecutionLogKey(6, ^uint64(0)), expectedInRange: false},
		{name: "owner key of another owner", prefix: OwnerOrderPrefix(owner), key: OwnerOrderKey(address("g1other"), 1), expectedInRange: false},
		{
			name:            "group whose interval shares digits",
			prefix:          GroupOrderPrefix(groupID),
			key:             GroupOrderKey(MakeGroupID("a.A", "b.B", 600, 0), 1),
			expectedInRange: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			end := PrefixEnd(tt.prefix)

			uassert.Equal(t, tt.expectedInRange, tt.key >= tt.prefix && tt.key < end)
		})
	}
}

func TestGroupOrderAmountKeyFields(t *testing.T) {
	groupID := MakeGroupID("a.A", "b.B", testMinute, 0)

	tests := []struct {
		name               string
		executionFeeRate   int64
		amountPerExecution int64
	}{
		{name: "one unit without a fee", executionFeeRate: 0, amountPerExecution: 1},
		{name: "across a byte boundary", executionFeeRate: 0x100, amountPerExecution: 0x100},
		{name: "the largest amount at the maximum rate", executionFeeRate: MaxExecutionFeeRate, amountPerExecution: math.MaxInt64},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			key := GroupOrderAmountKey(groupID, tt.executionFeeRate, tt.amountPerExecution, 7)

			uassert.Equal(t, tt.executionFeeRate, GroupOrderAmountKeyFeeRate(groupID, key))
			uassert.Equal(t, tt.amountPerExecution, GroupOrderAmountKeyAmount(groupID, key))
		})
	}
}

func TestFormatScheduleCursor(t *testing.T) {
	groupID := MakeGroupID("a.A", "b.B", testMinute, 0)

	tests := []struct {
		name            string
		nextExecutionAt int64
		groupID         string
		expected        string
	}{
		{name: "time and group", nextExecutionAt: 1234567890, groupID: groupID, expected: "1234567890|" + groupID},
		{name: "zero time", nextExecutionAt: 0, groupID: groupID, expected: "0|" + groupID},
		{name: "largest time", nextExecutionAt: math.MaxInt64, groupID: groupID, expected: "9223372036854775807|" + groupID},
		{name: "empty group", nextExecutionAt: 5, groupID: "", expected: "5|"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, FormatScheduleCursor(tt.nextExecutionAt, tt.groupID))
		})
	}
}

func TestParseScheduleCursor(t *testing.T) {
	groupID := MakeGroupID("a.A", "b.B", testMinute, 0)

	tests := []struct {
		name          string
		cursor        string
		expected      string
		expectedTime  int64
		expectedError error
	}{
		{name: "empty cursor starts from the beginning", cursor: "", expected: ""},
		{
			name:         "formatted cursor",
			cursor:       FormatScheduleCursor(1234567890, groupID),
			expected:     ScheduleKey(1234567890, groupID),
			expectedTime: 1234567890,
		},
		{
			name:         "largest time",
			cursor:       FormatScheduleCursor(math.MaxInt64, groupID),
			expected:     ScheduleKey(math.MaxInt64, groupID),
			expectedTime: math.MaxInt64,
		},
		{name: "zero time", cursor: "0|group", expected: ScheduleKey(0, "group"), expectedTime: 0},
		{name: "empty group after the separator", cursor: "5|", expected: ScheduleKey(5, ""), expectedTime: 5},
		{name: "group keeps later separators", cursor: "5|a|b", expected: ScheduleKey(5, "a|b"), expectedTime: 5},
		{name: "missing time", cursor: "|group", expectedError: ErrInvalidCursor},
		{name: "time above int64", cursor: "9223372036854775808|group", expectedError: ErrInvalidCursor},
		{name: "time with a sign", cursor: "+5|group", expected: ScheduleKey(5, "group"), expectedTime: 5},
		{name: "time with spaces", cursor: " 5|group", expectedError: ErrInvalidCursor},
		{name: "separator only", cursor: "|", expectedError: ErrInvalidCursor},
		{name: "non-numeric time", cursor: "abc|group", expectedError: ErrInvalidCursor},
		{name: "negative time", cursor: "-1|group", expectedError: ErrInvalidCursor},
		{name: "missing separator", cursor: "nogroupsep", expectedError: ErrInvalidCursor},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			key, err := ParseScheduleCursor(tt.cursor)
			if tt.expectedError != nil {
				uassert.ErrorIs(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, key)

			if key != "" {
				uassert.Equal(t, tt.expectedTime, ScheduleKeyTimestamp(key))
			}
		})
	}
}

func TestScheduleKeyTimestamp(t *testing.T) {
	tests := []struct {
		name      string
		timestamp int64
		groupID   string
	}{
		{name: "zero", timestamp: 0, groupID: "g"},
		{name: "typical", timestamp: 1234567890, groupID: "a.A:b.B:60:0"},
		{name: "largest", timestamp: math.MaxInt64, groupID: "g"},
		{name: "empty group", timestamp: 42, groupID: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			key := ScheduleKey(tt.timestamp, tt.groupID)

			uassert.Equal(t, tt.timestamp, ScheduleKeyTimestamp(key))
			uassert.Equal(t, tt.groupID, key[8:])
		})
	}
}

func TestExecutionLogKey(t *testing.T) {
	tests := []struct {
		name    string
		orderID uint64
		round   uint64
	}{
		{name: "first order and round", orderID: 1, round: 1},
		{name: "round zero", orderID: 1, round: 0},
		{name: "largest values", orderID: ^uint64(0), round: ^uint64(0)},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			key := ExecutionLogKey(tt.orderID, tt.round)

			uassert.Equal(t, 16, len(key))
			uassert.Equal(t, ExecutionLogPrefix(tt.orderID), key[:8])
			uassert.Equal(t, RoundKey(tt.round), key[8:])
			uassert.Equal(t, OrderKey(tt.orderID), ExecutionLogPrefix(tt.orderID))
		})
	}
}
