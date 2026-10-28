package impl

import (
	"strings"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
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

func TestClaimGroupOrdersRejects(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		groupID       string
		maxOrderCount int
		mutate        func(d *dcaOrderImpl)
		expectedError string
	}{
		{name: "zero page size", groupID: testGroupID, maxOrderCount: 0, expectedError: errInvalidAmount},
		{name: "negative page size", groupID: testGroupID, maxOrderCount: -1, expectedError: errInvalidAmount},
		{name: "missing group", groupID: "missing", maxOrderCount: 10, expectedError: errGroupNotFound},
		{
			name:          "index entry without its order",
			groupID:       testGroupID,
			maxOrderCount: 10,
			mutate: func(d *dcaOrderImpl) {
				d.store.GetOrdersByGroup().Set(pdca.GroupOrderKey(testGroupID, 99), uint64(99))
			},
			expectedError: errOrderNotFound,
		},
		{
			name:          "order with an invalid payout state",
			groupID:       testGroupID,
			maxOrderCount: 10,
			mutate: func(d *dcaOrderImpl) {
				mustOrder(d, 1).SetDebtX128(u256.One())
			},
			expectedError: errInvalidState,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			createFundedOrder(cur, d, testAliceAddr, 1000, 2)

			if tt.mutate != nil {
				tt.mutate(d)
			}

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
					d.ClaimGroupOrders(0, rlm, tt.groupID, 0, tt.maxOrderCount)
				})
			})
		})
	}
}

func TestClaimGroupOrders(cur realm, t *testing.T) {
	ensureStack(cur)

	// Each order sells 4 rounds, so it holds the logs 1-3 and 4-4.
	tests := []struct {
		name              string
		executedRounds    int
		maxClaimBatchSize int64
		startAfterOrderID uint64
		maxOrderCount     int
		expectedClaimed   int
		expectedCursor    uint64
		expectedLogsLeft  []int64 // per order 1-3; -1 when deleted
	}{
		{
			name:             "nothing executed pays and releases nothing",
			maxOrderCount:    10,
			expectedClaimed:  0,
			expectedCursor:   0,
			expectedLogsLeft: []int64{2, 2, 2},
		},
		{
			name:             "a round into a log pays but releases nothing",
			executedRounds:   1,
			maxOrderCount:    2,
			expectedClaimed:  2,
			expectedCursor:   2,
			expectedLogsLeft: []int64{2, 2, 2},
		},
		{
			name:             "first page after a full log",
			executedRounds:   3,
			maxOrderCount:    2,
			expectedClaimed:  2,
			expectedCursor:   2,
			expectedLogsLeft: []int64{1, 1, 2},
		},
		{
			name:              "last page after a full log",
			executedRounds:    3,
			startAfterOrderID: 2,
			maxOrderCount:     2,
			expectedClaimed:   1,
			expectedCursor:    0,
			expectedLogsLeft:  []int64{2, 2, 1},
		},
		{
			name:              "the batch size caps the page",
			executedRounds:    3,
			maxClaimBatchSize: 1,
			maxOrderCount:     10,
			expectedClaimed:   1,
			expectedCursor:    1,
			expectedLogsLeft:  []int64{1, 2, 2},
		},
		{
			name:             "finished orders complete and leave the index",
			executedRounds:   4,
			maxOrderCount:    10,
			expectedClaimed:  3,
			expectedCursor:   0,
			expectedLogsLeft: []int64{-1, -1, -1},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			if tt.maxClaimBatchSize > 0 {
				d.store.GetConfig().SetMaxClaimBatchSize(tt.maxClaimBatchSize)
			}

			owners := []address{testAliceAddr, testBobAddr, testAliceAddr}
			for _, owner := range owners {
				createFundedOrder(cur, d, owner, 1000, 4)
			}

			for i := 0; i < tt.executedRounds; i++ {
				executeDue(cur, d, testGroupID)
			}

			claimedOrderCount, nextCursor := 0, uint64(0)

			callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
				claimedOrderCount, nextCursor = d.ClaimGroupOrders(0, rlm, testGroupID, tt.startAfterOrderID, tt.maxOrderCount)
			})

			uassert.Equal(t, tt.expectedClaimed, claimedOrderCount)
			uassert.Equal(t, tt.expectedCursor, nextCursor)

			for i, expectedLogs := range tt.expectedLogsLeft {
				orderID := uint64(i + 1)
				if expectedLogs < 0 {
					_, err := d.getOrder(orderID)
					uassert.ErrorContains(t, err, errOrderNotFound)

					continue
				}

				// A claimed order keeps only the log of its unexecuted round.
				uassert.Equal(t, expectedLogs, mustOrder(d, orderID).ExecutionLogCount())
			}
		})
	}
}
