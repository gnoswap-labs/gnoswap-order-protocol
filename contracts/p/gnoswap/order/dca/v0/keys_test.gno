package dca

import (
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
		{name: "round keys", lower: RoundKey(255), higher: RoundKey(256)},
		{name: "schedule keys by time", lower: ScheduleKey(59, "z"), higher: ScheduleKey(60, "a")},
		{name: "schedule keys by group at the same time", lower: ScheduleKey(60, "a"), higher: ScheduleKey(60, "b")},
		{name: "group order keys", lower: GroupOrderKey(groupID, 9), higher: GroupOrderKey(groupID, 10)},
		{name: "execution log keys by round", lower: ExecutionLogKey(1, 255), higher: ExecutionLogKey(1, 256)},
		{name: "execution log keys by order first", lower: ExecutionLogKey(9, 1_000), higher: ExecutionLogKey(10, 1)},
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
		{name: "missing time", cursor: "|group", expectedError: ErrInvalidCursor},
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
