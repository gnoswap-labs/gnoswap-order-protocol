package impl

import (
	"strings"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	"gno.land/p/gnoswap/utils/v1"
	uassert "gno.land/p/nt/uassert/v0"
)

const (
	testGroupID = "gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0"
	testOtherID = "gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:3600:0"
)

// newIndexedDCAOrder indexes orders 1, 2, 3, 5, 8 under testGroupID
// and order 4 under testOtherID.
func newIndexedDCAOrder(cur realm) *dcaOrderImpl {
	d := newTestDCAOrder(cur)

	index := d.store.GetOrdersByGroup()
	for _, id := range []uint64{1, 2, 3, 5, 8} {
		index.Set(pdca.GroupOrderKey(testGroupID, id), id)
	}

	index.Set(pdca.GroupOrderKey(testOtherID, 4), uint64(4))

	return d
}

func TestGetGroupOrderIDs(cur realm, t *testing.T) {
	tests := []struct {
		name            string
		startAfterID    uint64
		limit           int
		expectedIDs     string
		expectedHasMore bool
	}{
		{name: "first page", startAfterID: 0, limit: 2, expectedIDs: "1,2", expectedHasMore: true},
		{name: "middle page", startAfterID: 2, limit: 2, expectedIDs: "3,5", expectedHasMore: true},
		{name: "partial last page", startAfterID: 5, limit: 2, expectedIDs: "8", expectedHasMore: false},
		{name: "exactly full last page", startAfterID: 3, limit: 2, expectedIDs: "5,8", expectedHasMore: false},
		{name: "after the last order", startAfterID: 8, limit: 2, expectedIDs: "", expectedHasMore: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newIndexedDCAOrder(cur)

			orderIDs, hasMore := d.getGroupOrderIDs(testGroupID, tt.startAfterID, tt.limit)

			uassert.Equal(t, tt.expectedIDs, formatOrderIDs(orderIDs))
			uassert.Equal(t, tt.expectedHasMore, hasMore)
		})
	}
}

func TestGetOrderIDsByGroup(cur realm, t *testing.T) {
	tests := []struct {
		name         string
		groupID      string
		startAfterID uint64
		count        int
		expected     string
	}{
		{name: "all orders of the group", groupID: testGroupID, startAfterID: 0, count: 10, expected: "1,2,3,5,8"},
		{name: "page of the group", groupID: testGroupID, startAfterID: 2, count: 2, expected: "3,5"},
		{name: "other group", groupID: testOtherID, startAfterID: 0, count: 10, expected: "4"},
		{name: "after the max id", groupID: testGroupID, startAfterID: ^uint64(0), count: 10, expected: ""},
		{name: "zero count", groupID: testGroupID, startAfterID: 0, count: 0, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newIndexedDCAOrder(cur)

			orderIDs, err := d.GetOrderIDsByGroup(tt.groupID, tt.startAfterID, tt.count)
			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, formatOrderIDs(orderIDs))
		})
	}
}

func formatOrderIDs(orderIDs []uint64) string {
	formatted := make([]string, 0, len(orderIDs))
	for _, orderID := range orderIDs {
		formatted = append(formatted, utils.FormatUint(orderID))
	}

	return strings.Join(formatted, ",")
}
