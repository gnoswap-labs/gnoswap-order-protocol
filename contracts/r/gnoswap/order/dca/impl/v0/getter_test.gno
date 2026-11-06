package impl

import (
	"strings"
	"testing"
	"time"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/utils/v1"
	rotree "gno.land/p/nt/bptree/rotree/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/router"
)

func TestEmptyGetters(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		actual   func(d *dcaOrderImpl) any
		expected any
	}{
		{name: "claimable amount", actual: func(d *dcaOrderImpl) any { return d.GetClaimableAmount(1) }, expected: int64(0)},
		{name: "next order id", actual: func(d *dcaOrderImpl) any { return d.GetNextOrderID() }, expected: uint64(1)},
		{name: "exists order", actual: func(d *dcaOrderImpl) any { return d.ExistsOrder(1) }, expected: false},
		{name: "exists group", actual: func(d *dcaOrderImpl) any { return d.ExistsGroup("missing") }, expected: false},
		{name: "group round marks", actual: func(d *dcaOrderImpl) any { return d.GetGroupRoundMarks("missing") == nil }, expected: true},
		{name: "orders", actual: func(d *dcaOrderImpl) any { return d.GetOrders().Size() }, expected: 0},
		{name: "orders by owner", actual: func(d *dcaOrderImpl) any { return d.GetOrdersByOwner().Size() }, expected: 0},
		{name: "groups", actual: func(d *dcaOrderImpl) any { return d.GetGroups().Size() }, expected: 0},
		{name: "orders by group", actual: func(d *dcaOrderImpl) any { return d.GetOrdersByGroup().Size() }, expected: 0},
		{name: "order amounts by group", actual: func(d *dcaOrderImpl) any { return d.GetOrderAmountsByGroup().Size() }, expected: 0},
		{name: "scheduled groups", actual: func(d *dcaOrderImpl) any { return d.GetScheduledGroups().Size() }, expected: 0},
		{name: "execution logs", actual: func(d *dcaOrderImpl) any { return d.GetExecutionLogs().Size() }, expected: 0},
		{name: "pending execution fees", actual: func(d *dcaOrderImpl) any { return d.GetPendingExecutionFees().Size() }, expected: 0},
		{name: "executable groups", actual: func(d *dcaOrderImpl) any { values, _ := d.GetExecutableGroups("", 10); return len(values) }, expected: 0},
		{name: "executable groups with zero count", actual: func(d *dcaOrderImpl) any { values, _ := d.GetExecutableGroups("", 0); return len(values) }, expected: 0},
		{name: "order ids by owner", actual: func(d *dcaOrderImpl) any {
			return len(d.GetOrderIDsByOwner(testMalloryAddr, 0, 10))
		}, expected: 0},
		{name: "order ids by group", actual: func(d *dcaOrderImpl) any { return len(d.GetOrderIDsByGroup("missing", 0, 10)) }, expected: 0},
		{name: "pending execution fee amount", actual: func(d *dcaOrderImpl) any { return d.GetPendingExecutionFeeAmount(testBarPath) }, expected: int64(0)},
		{name: "execution quote", actual: func(d *dcaOrderImpl) any { return d.GetExecutionQuote("missing") }, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(newTestDCAOrder(cur)))
		})
	}
}

func TestMissingGetters(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		call          func(d *dcaOrderImpl) error
		expectedError string
	}{
		{
			name:          "order",
			call:          func(d *dcaOrderImpl) error { _, err := d.GetOrder(1); return err },
			expectedError: errOrderNotFound,
		},
		{
			name:          "group",
			call:          func(d *dcaOrderImpl) error { _, err := d.GetGroup("missing"); return err },
			expectedError: errGroupNotFound,
		},
		{
			name:          "execution logs of a missing order",
			call:          func(d *dcaOrderImpl) error { _, err := d.GetOrderExecutionLogs(1, 10); return err },
			expectedError: errOrderNotFound,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.ErrorContains(t, tt.call(newTestDCAOrder(cur)), tt.expectedError)
		})
	}
}

func TestGetExecutableGroupsCursor(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		cursor        string
		expectedError string
	}{
		{name: "empty cursor", cursor: ""},
		{name: "formatted cursor", cursor: "1234567890|" + testFooPath + ":" + testBarPath + ":60:0"},
		{name: "malformed cursor", cursor: "not-a-cursor", expectedError: errInvalidCursor},
		{name: "negative timestamp", cursor: "-1|group", expectedError: errInvalidCursor},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			groups, err := d.GetExecutableGroups(tt.cursor, 10)
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, 0, len(groups))
		})
	}
}

func TestGettersReturnCopies(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)
	orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 2)

	tests := []struct {
		name   string
		mutate func(d *dcaOrderImpl)
	}{
		{name: "order", mutate: func(d *dcaOrderImpl) {
			order, err := d.GetOrder(orderID)
			uassert.NoError(t, err)
			order.SetDebtX128(u256.NewUint(9))
		}},
		{name: "group", mutate: func(d *dcaOrderImpl) {
			group, err := d.GetGroup(testGroupID)
			uassert.NoError(t, err)
			group.SetOrderAmount(9)
			group.SetAccumulatedOutputPerAmountX128(u256.NewUint(9))
			group.GetOrCreateRoundMark(2).SetOrderAmount(9)
		}},
		{name: "orders tree", mutate: func(d *dcaOrderImpl) {
			d.GetOrders().Get(pdca.OrderKey(orderID)).(*pdca.Order).SetDebtX128(u256.NewUint(9))
		}},
		{name: "groups tree", mutate: func(d *dcaOrderImpl) {
			group := d.GetGroups().Get(testGroupID).(*pdca.Group)
			group.SetOrderAmount(9)
			group.SetAccumulatedOutputPerAmountX128(u256.NewUint(9))
			group.GetOrCreateRoundMark(2).SetOrderAmount(9)
		}},
		{name: "group round marks", mutate: func(d *dcaOrderImpl) {
			d.GetGroupRoundMarks(testGroupID).Get(pdca.RoundKey(2)).(*pdca.RoundMark).SetOrderAmount(9)
		}},
		{name: "executable groups", mutate: func(d *dcaOrderImpl) {
			skipToDue(d, testGroupID)
			groups, err := d.GetExecutableGroups("", 10)
			uassert.NoError(t, err)
			uassert.Equal(t, 1, len(groups))
			groups[0].SetOrderAmount(9)
			groups[0].SetAccumulatedOutputPerAmountX128(u256.NewUint(9))
		}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			tt.mutate(d)

			uassert.Equal(t, "0", mustOrder(d, orderID).DebtX128().ToString())
			uassert.Equal(t, int64(1000), mustGroup(d, testGroupID).OrderAmount())
			uassert.Equal(t, "0", mustGroup(d, testGroupID).AccumulatedOutputPerAmountX128().ToString())
			uassert.Equal(t, int64(1000), mustGroup(d, testGroupID).GetRoundMark(2).OrderAmount())
			uassert.Equal(t, 1, mustGroup(d, testGroupID).RoundMarkCount())
		})
	}
}

func TestGroupCopiesLeaveOutRoundMarks(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)
	createFundedOrder(cur, d, testAliceAddr, 1000, 2)
	createFundedOrder(cur, d, testBobAddr, 1000, 3)
	skipToDue(d, testGroupID)

	tests := []struct {
		name  string
		group func() *pdca.Group
	}{
		{name: "GetGroup", group: func() *pdca.Group {
			group, err := d.GetGroup(testGroupID)
			uassert.NoError(t, err)

			return group
		}},
		{name: "GetGroups", group: func() *pdca.Group { return d.GetGroups().Get(testGroupID).(*pdca.Group) }},
		{name: "GetExecutableGroups", group: func() *pdca.Group {
			groups, err := d.GetExecutableGroups("", 10)
			uassert.NoError(t, err)

			return groups[0]
		}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := tt.group()
			uassert.Equal(t, int64(2000), group.OrderAmount())
			uassert.Equal(t, int64(2), group.ActiveOrderCount())
			uassert.Equal(t, 0, group.RoundMarkCount())
			uassert.Equal(t, 2, d.GetGroupRoundMarks(testGroupID).Size())
		})
	}
}

func TestGetClaimableAmount(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name           string
		orderID        uint64
		executedRounds int
		removeGroup    bool
		expectPositive bool
	}{
		{name: "missing order", orderID: 99},
		{name: "missing group", orderID: 1, removeGroup: true},
		{name: "nothing executed", orderID: 1},
		{name: "after a round", orderID: 1, executedRounds: 1, expectPositive: true},
		{name: "after the last round", orderID: 1, executedRounds: 2, expectPositive: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			createFundedOrder(cur, d, testAliceAddr, 1000, 2)

			for i := 0; i < tt.executedRounds; i++ {
				executeDue(cur, d, testGroupID)
			}

			if tt.removeGroup {
				d.store.GetGroups().Remove(testGroupID)
			}

			claimable := d.GetClaimableAmount(tt.orderID)
			uassert.Equal(t, tt.expectPositive, claimable > 0)

			if tt.expectPositive {
				claimed := int64(0)

				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, tt.orderID) })
				uassert.Equal(t, claimable, claimed)
			}
		})
	}
}

func TestGetClaimableAmountPanicsOnInvalidState(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)
	group := newTestGroup()
	order := newTestOrder(group, 100, 1)
	group.SetRound(order.EndRound())
	group.RemoveRoundMark(order.EndRound()) // the end round ran without its mark
	d.store.GetGroups().Set(group.ID(), group)
	d.store.GetOrders().Set(pdca.OrderKey(order.ID()), order)

	uassert.PanicsContains(t, cur, errInvalidState, func() { d.GetClaimableAmount(order.ID()) })
}

func TestGetOrderIDsByOwner(cur realm, t *testing.T) {
	tests := []struct {
		name         string
		owner        address
		startAfterID uint64
		count        int
		expected     string
	}{
		{name: "all orders of the owner", owner: testAliceAddr, startAfterID: 0, count: 10, expected: "1,3,5"},
		{name: "page after an id", owner: testAliceAddr, startAfterID: 1, count: 10, expected: "3,5"},
		{name: "page between ids", owner: testAliceAddr, startAfterID: 2, count: 1, expected: "3"},
		{name: "count limit", owner: testAliceAddr, startAfterID: 0, count: 2, expected: "1,3"},
		{name: "other owner", owner: testBobAddr, startAfterID: 0, count: 10, expected: "2,4"},
		{name: "after the last id", owner: testAliceAddr, startAfterID: 5, count: 10, expected: ""},
		{name: "after the max id", owner: testAliceAddr, startAfterID: ^uint64(0), count: 10, expected: ""},
		{name: "zero count", owner: testAliceAddr, startAfterID: 0, count: 0, expected: ""},
		{name: "negative count", owner: testAliceAddr, startAfterID: 0, count: -1, expected: ""},
		{name: "owner without orders", owner: testMalloryAddr, startAfterID: 0, count: 10, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			index := d.store.GetOrdersByOwner()
			for _, id := range []uint64{1, 3, 5} {
				index.Set(pdca.OwnerOrderKey(testAliceAddr, id), id)
			}

			for _, id := range []uint64{2, 4} {
				index.Set(pdca.OwnerOrderKey(testBobAddr, id), id)
			}

			orderIDs := d.GetOrderIDsByOwner(tt.owner, tt.startAfterID, tt.count)
			uassert.Equal(t, tt.expected, formatOrderIDs(orderIDs))
		})
	}
}

func TestGetGroups(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		offset   int
		count    int
		expected string
	}{
		{name: "first page", offset: 0, count: 2, expected: "a,b"},
		{name: "second page", offset: 2, count: 2, expected: "c"},
		{name: "all", offset: 0, count: 10, expected: "a,b,c"},
		{name: "offset past the end", offset: 5, count: 2, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			for _, groupID := range []string{"c", "a", "b"} {
				d.store.GetGroups().Set(groupID, newTestGroup())
			}

			groupIDs := []string{}
			d.GetGroups().IterateByOffset(tt.offset, tt.count, func(key string, _ any) bool {
				groupIDs = append(groupIDs, key)
				return false
			})

			uassert.Equal(t, tt.expected, strings.Join(groupIDs, ","))
		})
	}
}

func TestReadOnlyTreesTrackStore(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)
	orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 4)
	group := mustGroup(d, testGroupID)

	tests := []struct {
		name     string
		actual   func() any
		expected any
	}{
		{name: "next order id", actual: func() any { return d.GetNextOrderID() }, expected: orderID + 1},
		{name: "exists order", actual: func() any { return d.ExistsOrder(orderID) }, expected: true},
		{name: "exists group", actual: func() any { return d.ExistsGroup(testGroupID) }, expected: true},
		{name: "order", actual: func() any { return d.GetOrders().Get(pdca.OrderKey(orderID)).(*pdca.Order).ID() }, expected: orderID},
		{name: "owner index", actual: func() any { return d.GetOrdersByOwner().Get(pdca.OwnerOrderKey(testAliceAddr, orderID)) }, expected: orderID},
		{name: "group", actual: func() any { return d.GetGroups().Get(testGroupID).(*pdca.Group).OrderAmount() }, expected: int64(1000)},
		{name: "group index", actual: func() any { return d.GetOrdersByGroup().Get(pdca.GroupOrderKey(testGroupID, orderID)) }, expected: orderID},
		{name: "group amount index", actual: func() any {
			return d.GetOrderAmountsByGroup().Get(pdca.GroupOrderAmountKey(testGroupID, 1000, orderID))
		}, expected: uint64(4)},
		{name: "schedule", actual: func() any {
			return d.GetScheduledGroups().Get(pdca.ScheduleKey(group.NextExecutionTimestamp(), testGroupID))
		}, expected: testGroupID},
		{name: "round mark", actual: func() any {
			return d.GetGroupRoundMarks(testGroupID).Get(pdca.RoundKey(4)).(*pdca.RoundMark).OrderCount()
		}, expected: int64(1)},
		{name: "execution logs", actual: func() any { return d.GetExecutionLogs().Size() }, expected: 2},
		{name: "first execution log", actual: func() any { return d.GetExecutionLogs().Get(pdca.ExecutionLogKey(orderID, 1)) }, expected: uint64(3)},
		{name: "whitelisted pools", actual: func() any { return d.GetWhitelistedPools().Size() > 0 }, expected: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual())
		})
	}
}

func TestReadOnlyTreesRejectWrites(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)
	d.store.GetGroups().Set(testGroupID, newTestGroup())

	trees := map[string]func() *rotree.ReadOnlyTree{
		"orders":                 d.GetOrders,
		"orders by owner":        d.GetOrdersByOwner,
		"groups":                 d.GetGroups,
		"group round marks":      func() *rotree.ReadOnlyTree { return d.GetGroupRoundMarks(testGroupID) },
		"orders by group":        d.GetOrdersByGroup,
		"scheduled groups":       d.GetScheduledGroups,
		"execution logs":         d.GetExecutionLogs,
		"whitelisted pools":      d.GetWhitelistedPools,
		"pending execution fees": d.GetPendingExecutionFees,
	}

	for name, tree := range trees {
		t.Run(name, func(cur realm, t *testing.T) {
			uassert.PanicsWithMessage(t, cur, "Set operation not supported on ReadOnlyTree", func() { tree().Set("k", 1) })
			uassert.PanicsWithMessage(t, cur, "Remove operation not supported on ReadOnlyTree", func() { tree().Remove("k") })
		})
	}
}

func TestGetExecutableGroups(cur realm, t *testing.T) {
	now := time.Now().Unix()

	tests := []struct {
		name     string
		cursor   func(d *dcaOrderImpl) string
		count    int
		expected string
	}{
		{name: "due groups oldest first", count: 10, expected: "oldest,older"},
		{name: "count limit", count: 1, expected: "oldest"},
		{
			name:     "after the cursor",
			cursor:   func(d *dcaOrderImpl) string { return pdca.FormatScheduleCursor(now-20, "oldest") },
			count:    10,
			expected: "older",
		},
		{
			// A cursor of a group executed since keeps its schedule position.
			name:     "cursor of a removed entry",
			cursor:   func(d *dcaOrderImpl) string { return pdca.FormatScheduleCursor(now-15, "gone") },
			count:    10,
			expected: "older",
		},
		{
			name:     "cursor after every due group",
			cursor:   func(d *dcaOrderImpl) string { return pdca.FormatScheduleCursor(now-10, "older") },
			count:    10,
			expected: "",
		},
		{name: "zero count", count: 0, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			seedNamedGroup(d, "older", 1000, now-10)
			seedNamedGroup(d, "oldest", 1000, now-20)
			seedNamedGroup(d, "future", 1000, now+10)
			seedNamedGroup(d, "idle", 0, now-30) // not indexed

			cursor := ""
			if tt.cursor != nil {
				cursor = tt.cursor(d)
			}

			groups, err := d.GetExecutableGroups(cursor, tt.count)
			uassert.NoError(t, err)

			groupIDs := []string{}
			for _, group := range groups {
				groupIDs = append(groupIDs, group.ID())
			}

			uassert.Equal(t, tt.expected, strings.Join(groupIDs, ","))
		})
	}
}

// seedNamedGroup stores a scheduled group under a short test ID.
func seedNamedGroup(d *dcaOrderImpl, groupID string, orderAmount int64, nextExecutionTimestamp int64) {
	group := pdca.NewGroup(groupID, testFooPath, testBarPath, intervalMinute, 0, nextExecutionTimestamp)
	d.store.GetGroups().Set(groupID, group)

	if err := d.rescheduleGroup(group, orderAmount, nextExecutionTimestamp); err != nil {
		panic(err.Error())
	}
}

func TestGetExecutableGroupsMissingGroup(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)
	d.store.GetScheduledGroups().Set(pdca.ScheduleKey(1, "ghost"), "ghost")

	groups, err := d.GetExecutableGroups("", 10)
	uassert.ErrorContains(t, err, errGroupNotFound)
	uassert.Equal(t, 0, len(groups))
}

func TestGetOrderExecutionLogs(cur realm, t *testing.T) {
	// An order of 7 rounds has the logs 1-3, 4-6, and 7-7.
	tests := []struct {
		name           string
		count          int
		expectedRounds [][2]uint64
	}{
		{name: "all logs", count: 10, expectedRounds: [][2]uint64{{1, 3}, {4, 6}, {7, 7}}},
		{name: "first page", count: 2, expectedRounds: [][2]uint64{{1, 3}, {4, 6}}},
		{name: "zero count", count: 0, expectedRounds: [][2]uint64{}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			order := newTestOrder(newTestGroup(), 100, 7)
			d.store.GetOrders().Set(pdca.OrderKey(order.ID()), order)
			pdca.AllocateExecutionLogs(d.store.GetExecutionLogs(), order)

			logs, err := d.GetOrderExecutionLogs(order.ID(), tt.count)
			uassert.NoError(t, err)
			uassert.Equal(t, len(tt.expectedRounds), len(logs))

			for i, rounds := range tt.expectedRounds {
				uassert.Equal(t, rounds[0], logs[i].FirstRound())
				uassert.Equal(t, rounds[1], logs[i].LastRound())
				uassert.Equal(t, int64(100), logs[i].AmountIn())
			}
		})
	}
}

func TestGetExecutionQuote(cur realm, t *testing.T) {
	ensureStack(cur)
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	bazPool := ensurePool(cur, testBarPath, testBazPath, testFee500, "1000000")

	tests := []struct {
		name               string
		setup              func(d *dcaOrderImpl) string // returns the group ID
		executionFeeRate   int64
		expectedAmountIn   string
		expectedExecutable string
		expectedPool       string
		expectedCandidates []string // pool paths, in fee order
		expectIneligible   bool
	}{
		{
			name:               "idle group quotes nothing",
			setup:              func(d *dcaOrderImpl) string { return seedGroup(d, testFooPath, testBarPath, 0, time.Now().Unix()) },
			expectedAmountIn:   "0",
			expectedExecutable: "false",
		},
		{
			name:               "due group picks the deep pool",
			setup:              func(d *dcaOrderImpl) string { return seedGroup(d, testFooPath, testBarPath, 10_000, time.Now().Unix()) },
			expectedAmountIn:   "10000",
			expectedExecutable: "true",
			expectedPool:       deepPool,
			expectedCandidates: []string{shallowPool, deepPool},
		},
		{
			name: "group not due yet is still quoted",
			setup: func(d *dcaOrderImpl) string {
				return seedGroup(d, testFooPath, testBarPath, 10_000, time.Now().Unix()+60)
			},
			expectedAmountIn:   "10000",
			expectedExecutable: "false",
			expectedPool:       deepPool,
			expectedCandidates: []string{shallowPool, deepPool},
		},
		{
			name:               "execution fee is deducted from the expected output",
			setup:              func(d *dcaOrderImpl) string { return seedGroup(d, testFooPath, testBarPath, 10_000, time.Now().Unix()) },
			executionFeeRate:   100,
			expectedAmountIn:   "10000",
			expectedExecutable: "true",
			expectedPool:       deepPool,
			expectedCandidates: []string{shallowPool, deepPool},
		},
		{
			name:               "a single pool is quoted too",
			setup:              func(d *dcaOrderImpl) string { return seedGroup(d, testBazPath, testBarPath, 1000, time.Now().Unix()) },
			expectedAmountIn:   "1000",
			expectedExecutable: "true",
			expectedPool:       bazPool,
			expectedCandidates: []string{bazPool},
		},
		{
			name:               "pair without a pool",
			setup:              func(d *dcaOrderImpl) string { return seedGroup(d, testFooPath, testBazPath, 1000, time.Now().Unix()) },
			expectedAmountIn:   "1000",
			expectedExecutable: "true",
		},
		{
			name: "no pool can fill the round",
			setup: func(d *dcaOrderImpl) string {
				return seedGroup(d, testFooPath, testBarPath, 10_000_000_000_000, time.Now().Unix())
			},
			expectedAmountIn:   "10000000000000",
			expectedExecutable: "true",
			expectedCandidates: []string{shallowPool, deepPool},
			expectIneligible:   true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetExecutionFeeRate(tt.executionFeeRate)

			quote := d.GetExecutionQuote(tt.setup(d))

			uassert.Equal(t, tt.expectedAmountIn, quoteField(quote, "amountIn"))
			uassert.Equal(t, tt.expectedExecutable, executableField(quote))
			uassert.Equal(t, tt.expectedPool, quoteField(quote, "selectedPool"))
			uassert.Equal(t, len(tt.expectedCandidates), strings.Count(quote, `"poolPath"`))

			for _, poolPath := range tt.expectedCandidates {
				uassert.True(t, strings.Contains(quote, `"poolPath":"`+poolPath+`"`), quote)
			}

			uassert.Equal(t, tt.expectIneligible, strings.Contains(quote, `"eligible":false`), quote)

			expectedAmountOut := quoteInt(quote, "expectedAmountOut")
			expectedExecutionFee := quoteInt(quote, "expectedExecutionFeeAmount")

			// The execution fee, the only fee, is taken from the expected swap output.
			uassert.Equal(t, tt.expectedPool != "", expectedAmountOut > 0)
			uassert.Equal(t, expectedAmountOut*tt.executionFeeRate/pdca.BasisPointDenominator, expectedExecutionFee)
			uassert.Equal(t, expectedAmountOut-expectedExecutionFee, quoteInt(quote, "expectedOrderAmountOut"))
			uassert.Equal(t, utils.FormatInt(tt.executionFeeRate), quoteField(quote, "executionFeeRate"))
		})
	}
}

// executableField reads the boolean executable field of a quote.
func executableField(quote string) string {
	if strings.Contains(quote, `"executable":true`) {
		return "true"
	}

	return "false"
}

func TestDeductRouterFee(t *testing.T) {
	tests := []struct {
		name          string
		amount        int64
		routerFeeRate uint64
		expected      int64
	}{
		{name: "no fee", amount: 10_000, routerFeeRate: 0, expected: 10_000},
		{name: "0.15% fee", amount: 10_000, routerFeeRate: 15, expected: 9_985},
		{name: "fee rounds down", amount: 999, routerFeeRate: 15, expected: 998},
		{name: "fee below one unit", amount: 66, routerFeeRate: 15, expected: 66},
		{name: "zero amount", amount: 0, routerFeeRate: 15, expected: 0},
		{name: "full fee", amount: 10_000, routerFeeRate: 10_000, expected: 0},
		{name: "max amount", amount: 9_223_372_036_854_775_807, routerFeeRate: 15, expected: 9_209_536_978_799_493_644},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, deductRouterFee(tt.amount, tt.routerFeeRate))
		})
	}
}

func TestDeductRouterFeeMatchesRouter(cur realm, t *testing.T) {
	uassert.Equal(t, int64(10_000)-int64(10_000)*int64(router.GetSwapFee())/10_000, deductRouterFee(10_000, router.GetSwapFee()))
}

func TestIsGroupExecutable(t *testing.T) {
	tests := []struct {
		name             string
		orderAmount      int64
		currentTimestamp int64
		expected         bool
	}{
		{name: "due", orderAmount: 100, currentTimestamp: 1_000, expected: true},
		{name: "past due", orderAmount: 100, currentTimestamp: 2_000, expected: true},
		{name: "not due", orderAmount: 100, currentTimestamp: 999, expected: false},
		{name: "idle", orderAmount: 0, currentTimestamp: 2_000, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			group := newTestGroup() // due at 1000
			group.SetOrderAmount(tt.orderAmount)

			uassert.Equal(t, tt.expected, isGroupExecutable(group, tt.currentTimestamp))
		})
	}
}

func TestGetExecutionQuoteOfIdleGroupWithMaxFee(cur realm, t *testing.T) {
	ensureStack(cur)

	d := newTestDCAOrder(cur)
	d.store.GetConfig().SetExecutionFeeRate(1_000)
	groupID := seedGroup(d, testFooPath, testBarPath, 0, 0)

	quote := d.GetExecutionQuote(groupID)

	tests := []struct {
		name     string
		key      string
		expected string
	}{
		{name: "no input", key: "amountIn", expected: "0"},
		{name: "the rate is still reported", key: "executionFeeRate", expected: "1000"},
		{name: "no execution fee", key: "expectedExecutionFeeAmount", expected: "0"},
		{name: "nothing for the orders", key: "expectedOrderAmountOut", expected: "0"},
		{name: "no pool selected", key: "selectedPool", expected: ""},
		{name: "not executable", key: "expectedAmountOut", expected: "0"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, quoteField(quote, tt.key))
		})
	}
}
