package manager

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestTimePointComparisons(t *testing.T) {
	tests := []struct {
		name           string
		a              TimePoint
		b              TimePoint
		expectedAfter  bool
		expectedBefore bool
		expectedEqual  bool
	}{
		{name: "later", a: 20, b: 10, expectedAfter: true},
		{name: "earlier", a: 10, b: 20, expectedBefore: true},
		{name: "same", a: 10, b: 10, expectedEqual: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expectedAfter, tt.a.After(tt.b))
			uassert.Equal(t, tt.expectedBefore, tt.a.Before(tt.b))
			uassert.Equal(t, tt.expectedEqual, tt.a.Equal(tt.b))
		})
	}
}

func TestTimePointConversions(t *testing.T) {
	tests := []struct {
		name           string
		timePoint      TimePoint
		expectedString string
		expectedInt64  int64
		expectedZero   bool
	}{
		{name: "zero", timePoint: NewTimePoint(0), expectedString: "0", expectedInt64: 0, expectedZero: true},
		{name: "positive", timePoint: NewTimePoint(1_700_000_000), expectedString: "1700000000", expectedInt64: 1_700_000_000},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expectedString, tt.timePoint.String())
			uassert.Equal(t, tt.expectedInt64, tt.timePoint.Int64())
			uassert.Equal(t, tt.expectedZero, tt.timePoint.IsZero())
		})
	}
}
