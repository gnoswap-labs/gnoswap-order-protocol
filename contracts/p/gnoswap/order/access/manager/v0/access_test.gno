package manager

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestAccessIsActiveAt(t *testing.T) {
	tests := []struct {
		name          string
		access        Access
		at            TimePoint
		expectedSince TimePoint
		expected      bool
	}{
		{name: "zero since is never active", access: NewAccess(0), at: 1_000, expectedSince: 0, expected: false},
		{name: "active from since", access: NewAccess(100), at: 100, expectedSince: 100, expected: true},
		{name: "not active before since", access: NewAccess(100), at: 99, expectedSince: 100, expected: false},
		{name: "delay shifts since", access: NewAccessWithDelay(100, 20), at: 119, expectedSince: 120, expected: false},
		{name: "active after the delay", access: NewAccessWithDelay(100, 20), at: 120, expectedSince: 120, expected: true},
		{name: "delay keeps a zero since", access: NewAccessWithDelay(0, 20), at: 1_000, expectedSince: 0, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expectedSince.Int64(), tt.access.Since.Int64())
			uassert.Equal(t, tt.expected, tt.access.isActiveAt(tt.at))
		})
	}
}
