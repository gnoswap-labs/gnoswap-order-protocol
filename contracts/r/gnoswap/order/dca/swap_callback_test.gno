package dca

import (
	"chain"
	"testing"

	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/pool"
)

const (
	testSwapToken = "gno.land/r/demo/unregistered.TOKEN"
	testPoolPath  = "gno.land/r/gnoswap/pool"
)

// setTestExecuting sets the execution lock a round holds during its swap.
func setTestExecuting(cur realm, t *testing.T, executing bool) {
	urequire.NoError(t, NewDCAOrderStore(kvStore).SetExecuting(0, cur, executing))
}

// callAsPool invokes callback as the pool realm, the only caller it pays,
// then makes this realm the caller again for the test's own writes.
func callAsPool(cur realm, callback func(cur realm, amount0Delta, amount1Delta int64, _ *pool.CallbackMarker) error, amount0Delta, amount1Delta int64) error {
	testing.SetRealm(testing.NewCodeRealm(testPoolPath))
	defer testing.SetRealm(testing.NewCodeRealm(testDomainPath))

	return callback(cross(cur), amount0Delta, amount1Delta, nil)
}

func TestNewSwapCallbackRejectsAForeignRealm(cur realm, t *testing.T) {
	resetTestState(cur, t)

	uassert.PanicsWithMessage(t, cur, ErrSpoofedRealm, func() {
		NewSwapCallback(0, cur.Previous(), testSwapToken, true, 100)
	})
}

func TestNewSwapCallbackRejectsANonPositiveMaximum(cur realm, t *testing.T) {
	resetTestState(cur, t)

	for _, maxAmountIn := range []int64{0, -1} {
		uassert.PanicsContains(t, cur, ErrInvalidSwapCallback, func() {
			NewSwapCallback(0, cur, testSwapToken, true, maxAmountIn)
		})
	}
}

func TestSwapCallbackPaysOnlyThePool(cur realm, t *testing.T) {
	resetTestState(cur, t)

	setTestExecuting(cur, t, true)
	defer setTestExecuting(cur, t, false)

	callback := NewSwapCallback(0, cur, testSwapToken, true, 100)

	err := callback(cross(cur), 100, -90, nil)
	uassert.ErrorContains(t, err, ErrInvalidSwapCallback)
	uassert.ErrorContains(t, err, "caller is not the pool")
}

func TestSwapCallbackPaysOnlyDuringARound(cur realm, t *testing.T) {
	resetTestState(cur, t)

	callback := NewSwapCallback(0, cur, testSwapToken, true, 100)

	err := callAsPool(cur, callback, 100, -90)
	uassert.ErrorContains(t, err, "no round swap awaits payment")
}

func TestSwapCallbackRejectsDeltasOtherThanTheRoundInput(cur realm, t *testing.T) {
	tests := []struct {
		name         string
		zeroForOne   bool
		amount0Delta int64
		amount1Delta int64
	}{
		{name: "nothing owed: no liquidity", zeroForOne: true, amount0Delta: 0, amount1Delta: 0},
		{name: "negative input", zeroForOne: true, amount0Delta: -1, amount1Delta: -90},
		{name: "positive output", zeroForOne: true, amount0Delta: 100, amount1Delta: 1},
		{name: "input above the maximum", zeroForOne: true, amount0Delta: 101, amount1Delta: -90},
		{name: "input on the other token", zeroForOne: false, amount0Delta: 100, amount1Delta: -90},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)

			setTestExecuting(cur, t, true)
			defer setTestExecuting(cur, t, false)

			callback := NewSwapCallback(0, cur, testSwapToken, tt.zeroForOne, 100)

			err := callAsPool(cur, callback, tt.amount0Delta, tt.amount1Delta)
			uassert.ErrorContains(t, err, ErrInvalidSwapCallback)
		})
	}
}

func TestSwapCallbackPaysOnce(cur realm, t *testing.T) {
	resetTestState(cur, t)

	setTestExecuting(cur, t, true)
	defer setTestExecuting(cur, t, false)

	callback := NewSwapCallback(0, cur, testSwapToken, true, 100)

	// The first valid call passes every check and reaches the transfer, which
	// fails only because the test token is not registered.
	uassert.AbortsContains(t, cur, "token is not registered", func() {
		callAsPool(cur, callback, 100, -90)
	})

	err := callAsPool(cur, callback, 100, -90)
	uassert.ErrorContains(t, err, "no round swap awaits payment")
}

func TestTestPoolPathIsThePoolRole(t *testing.T) {
	uassert.Equal(t, access.MustGetAddress(prbac.ROLE_POOL.String()), chain.PackageAddress(testPoolPath))
}
