package dca

import (
	"strconv"
	"strings"

	"gno.land/p/gnoswap/utils/v1"
)

// MakeGroupID builds the group key "tokenIn:tokenOut:interval".
func MakeGroupID(tokenIn string, tokenOut string, interval int64) string {
	return tokenIn + ":" + tokenOut + ":" + utils.FormatInt(interval)
}

// OrderKey encodes an order ID so B+tree order matches numeric order.
func OrderKey(orderID uint64) string {
	return utils.EncodeUint64(orderID)
}

// RoundKey encodes a round so B+tree order matches numeric order.
func RoundKey(round uint64) string {
	return utils.EncodeUint64(round)
}

// OwnerOrderPrefix is the common prefix of an owner's index keys.
func OwnerOrderPrefix(owner address) string {
	return owner.String() + "/"
}

// OwnerOrderKey sorts an owner's orders by ID under OwnerOrderPrefix.
func OwnerOrderKey(owner address, orderID uint64) string {
	return OwnerOrderPrefix(owner) + utils.EncodeUint64(orderID)
}

// GroupOrderPrefix is the common prefix of a group's order index keys.
// Token paths contain no ':', so one group's prefix never starts another's.
func GroupOrderPrefix(groupID string) string {
	return groupID + "/"
}

// GroupOrderKey sorts a group's orders by ID under GroupOrderPrefix.
func GroupOrderKey(groupID string, orderID uint64) string {
	return GroupOrderPrefix(groupID) + utils.EncodeUint64(orderID)
}

// PrefixEnd is an exclusive upper bound for prefix + 8-byte encoded ID keys.
// Nine 0xff bytes sort after every 8-byte suffix.
func PrefixEnd(prefix string) string {
	return prefix + "\xff\xff\xff\xff\xff\xff\xff\xff\xff"
}

// ScheduleKey orders groups by next execution time, then group ID.
func ScheduleKey(nextExecutionAt int64, groupID string) string {
	return utils.EncodeUint64(uint64(nextExecutionAt)) + groupID
}

// ScheduleKeyTime extracts the next execution time from a ScheduleKey.
func ScheduleKeyTime(key string) int64 {
	return int64(utils.DecodeUint64(key[:8]))
}

// FormatScheduleCursor renders a schedule entry as "<nextExecutionAt>|<groupID>".
func FormatScheduleCursor(nextExecutionAt int64, groupID string) string {
	return utils.FormatInt(nextExecutionAt) + "|" + groupID
}

// ParseScheduleCursor converts a "<nextExecutionAt>|<groupID>" cursor
// back to its ScheduleKey.
// An empty cursor yields an empty key, i.e. the start of the index.
// A malformed cursor returns ErrInvalidCursor.
func ParseScheduleCursor(cursor string) (string, error) {
	if cursor == "" {
		return "", nil
	}

	sep := strings.Index(cursor, "|")
	if sep <= 0 {
		return "", ErrInvalidCursor
	}

	next, err := strconv.ParseInt(cursor[:sep], 10, 64)
	if err != nil || next < 0 {
		return "", ErrInvalidCursor
	}

	return ScheduleKey(next, cursor[sep+1:]), nil
}
