package impl

import (
	"errors"
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func TestParseRouterAmountBoundaries(cur realm, t *testing.T) {
	tests := []struct {
		name       string
		value      string
		wantAmount int64
		wantError  error
	}{
		{name: "zero", value: "0", wantAmount: 0},
		{name: "one", value: "1", wantAmount: 1},
		{name: "maximum int64", value: "9223372036854775807", wantAmount: 9223372036854775807},
		{name: "empty", value: "", wantError: plimit.ErrInvalidFillAmount},
		{name: "nonnumeric", value: "abc", wantError: plimit.ErrInvalidFillAmount},
		{name: "decimal", value: "1.5", wantError: plimit.ErrInvalidFillAmount},
		{name: "negative", value: "-1", wantError: plimit.ErrInvalidFillAmount},
		{name: "above maximum int64", value: "9223372036854775808", wantError: plimit.ErrInvalidFillAmount},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			amount, err := parseRouterAmount(tt.value)
			uassert.Equal(t, tt.wantAmount, amount)

			if tt.wantError != nil {
				uassert.True(t, errors.Is(err, tt.wantError), "invalid Router amounts return ErrInvalidFillAmount")
				return
			}

			urequire.NoError(t, err)
		})
	}
}
