package impl

import (
	"errors"
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func TestPoolSwapAmountsValidateSignedDeltas(cur realm, t *testing.T) {
	tests := []struct {
		name       string
		amount0    string
		amount1    string
		zeroForOne bool
		wantInput  int64
		wantOutput int64
		wantError  error
	}{
		{name: "zero for one", amount0: "11", amount1: "-9", zeroForOne: true, wantInput: 11, wantOutput: 9},
		{name: "one for zero", amount0: "-9", amount1: "11", wantInput: 11, wantOutput: 9},
		{name: "zero input delta", amount0: "0", amount1: "-1", zeroForOne: true, wantError: plimit.ErrInvalidFillAmount},
		{name: "negative input delta", amount0: "-1", amount1: "-1", zeroForOne: true, wantError: plimit.ErrInvalidFillAmount},
		{name: "positive delta on the wrong input side", amount0: "1", amount1: "-1", wantError: plimit.ErrInvalidFillAmount},
		{name: "positive output delta", amount0: "5", amount1: "1", zeroForOne: true, wantError: plimit.ErrInsufficientOutput},
		{name: "zero output delta", amount0: "5", amount1: "0", zeroForOne: true, wantError: plimit.ErrInsufficientOutput},
		{name: "minimum int64 output delta", amount0: "5", amount1: "-9223372036854775808", zeroForOne: true, wantError: plimit.ErrAmountOverflow},
		{name: "input outside int64", amount0: "9223372036854775808", amount1: "-1", zeroForOne: true, wantError: plimit.ErrInvalidFillAmount},
		{name: "output outside int64", amount0: "5", amount1: "-9223372036854775809", zeroForOne: true, wantError: plimit.ErrAmountOverflow},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			actualInput, actualOutput, err := poolSwapAmounts(tt.amount0, tt.amount1, tt.zeroForOne)
			uassert.Equal(t, tt.wantInput, actualInput)
			uassert.Equal(t, tt.wantOutput, actualOutput)

			if tt.wantError != nil {
				uassert.True(t, errors.Is(err, tt.wantError), "malformed signed pool deltas return the expected error")
				return
			}

			urequire.NoError(t, err)
		})
	}
}
