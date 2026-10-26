package impl

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestEmptyGetters(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		actual   func(d *dcaOrderImpl) any
		expected any
	}{
		{name: "order", actual: func(d *dcaOrderImpl) any { return d.GetOrderJSON(1) }, expected: ""},
		{name: "group", actual: func(d *dcaOrderImpl) any { return d.GetGroupJSON("missing") }, expected: ""},
		{name: "claimable", actual: func(d *dcaOrderImpl) any { return d.GetClaimable(1) }, expected: int64(0)},
		{name: "pending fee", actual: func(d *dcaOrderImpl) any { return d.GetPendingFee(testFooPath) }, expected: int64(0)},
		{name: "group ids", actual: func(d *dcaOrderImpl) any { return d.GetGroupIDs(0, 10) }, expected: ""},
		{name: "group ids with negative offset", actual: func(d *dcaOrderImpl) any { return d.GetGroupIDs(-1, 10) }, expected: ""},
		{name: "executable groups", actual: func(d *dcaOrderImpl) any { return d.GetExecutableGroups("", 10) }, expected: ""},
		{name: "executable groups with zero count", actual: func(d *dcaOrderImpl) any { return d.GetExecutableGroups("", 0) }, expected: ""},
		{name: "order ids by owner", actual: func(d *dcaOrderImpl) any { return d.GetOrderIDsByOwner(testMalloryAddr, 0, 10) }, expected: ""},
		{name: "order ids by group", actual: func(d *dcaOrderImpl) any { return d.GetOrderIDsByGroup("missing", 0, 10) }, expected: ""},
		{name: "execution quote", actual: func(d *dcaOrderImpl) any { return d.GetExecutionQuote("missing") }, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			uassert.Equal(t, tt.expected, tt.actual(newTestDCAOrder(cur)))
		})
	}
}

func TestGetExecutableGroupsCursor(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		cursor        string
		expectedPanic string
	}{
		{name: "empty cursor", cursor: ""},
		{name: "formatted cursor", cursor: "1234567890|" + testFooPath + ":" + testBarPath + ":60"},
		{name: "malformed cursor", cursor: "not-a-cursor", expectedPanic: errInvalidCursor},
		{name: "negative time", cursor: "-1|group", expectedPanic: errInvalidCursor},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, func() {
					d.GetExecutableGroups(tt.cursor, 10)
				})
				return
			}

			uassert.Equal(t, "", d.GetExecutableGroups(tt.cursor, 10))
		})
	}
}
