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
		{name: "claimable amount", actual: func(d *dcaOrderImpl) any { return d.GetClaimableAmount(1) }, expected: int64(0)},
		{name: "group ids", actual: func(d *dcaOrderImpl) any { values, _ := d.GetGroupIDs(0, 10); return len(values) }, expected: 0},
		{name: "group ids with negative offset", actual: func(d *dcaOrderImpl) any { values, _ := d.GetGroupIDs(-1, 10); return len(values) }, expected: 0},
		{name: "executable groups", actual: func(d *dcaOrderImpl) any { values, _ := d.GetExecutableGroups("", 10); return len(values) }, expected: 0},
		{name: "executable groups with zero count", actual: func(d *dcaOrderImpl) any { values, _ := d.GetExecutableGroups("", 0); return len(values) }, expected: 0},
		{name: "order ids by owner", actual: func(d *dcaOrderImpl) any {
			values, _ := d.GetOrderIDsByOwner(testMalloryAddr, 0, 10)
			return len(values)
		}, expected: 0},
		{name: "order ids by group", actual: func(d *dcaOrderImpl) any { values, _ := d.GetOrderIDsByGroup("missing", 0, 10); return len(values) }, expected: 0},
		{name: "pending protocol fee amount", actual: func(d *dcaOrderImpl) any { return d.GetPendingProtocolFeeAmount(testBarPath) }, expected: int64(0)},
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
			call:          func(d *dcaOrderImpl) error { _, err := d.GetExecutionLogs(1, 10); return err },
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
