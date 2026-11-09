package limit

import (
	"testing"

	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	swapCallbackProxyPath   = "gno.land/r/gnoswap/order/limit"
	swapCallbackPoolPath    = "gno.land/r/gnoswap/pool"
	swapCallbackForeignPath = "gno.land/r/gnoswap/order/limit_foreign"
	swapCallbackFooPath     = "gno.land/r/onbloc/foo.FOO"
)

func newTestSwapCallback(cur realm, tokenIn string, zeroForOne bool, maxAmountIn int64) func(cur realm, amount0Delta, amount1Delta int64, marker *pool.CallbackMarker) error {
	proxyRealm := testing.NewCodeRealm(swapCallbackProxyPath)
	testing.SetRealm(proxyRealm)

	return NewSwapCallback(0, cur, tokenIn, zeroForOne, maxAmountIn)
}

func invokeTestSwapCallback(cur realm, callerPath string, callback func(cur realm, amount0Delta, amount1Delta int64, marker *pool.CallbackMarker) error, amount0Delta, amount1Delta int64, marker *pool.CallbackMarker) error {
	callerRealm := testing.NewCodeRealm(callerPath)
	testing.SetRealm(callerRealm)

	return callback(cross(cur), amount0Delta, amount1Delta, marker)
}

func newTestPoolCallbackMarker() *pool.CallbackMarker {
	testing.SetRealm(testing.NewCodeRealm(swapCallbackPoolPath))
	return pool.NewCallbackMarker()
}

func TestNewSwapCallbackRejectsForeignRealmCreation(cur realm, t *testing.T) {
	foreignRealm := testing.NewCodeRealm(swapCallbackForeignPath)
	testing.SetRealm(foreignRealm)

	uassert.PanicsContains(t, cur, errInvalidSwapCallback, func() {
		NewSwapCallback(0, cur, swapCallbackFooPath, true, 10)
	})
}

func TestSwapCallbackRejectsForeignInvocation(cur realm, t *testing.T) {
	callback := newTestSwapCallback(cur, swapCallbackFooPath, true, 10)
	marker := newTestPoolCallbackMarker()

	err := invokeTestSwapCallback(cur, swapCallbackForeignPath, callback, 2, -1, marker)
	uassert.ErrorContains(t, err, errInvalidSwapCallback)
}

func TestSwapCallbackRejectsInvalidMarkerAndDeltas(cur realm, t *testing.T) {
	marker := newTestPoolCallbackMarker()
	zeroForOne := newTestSwapCallback(cur, swapCallbackFooPath, true, 10)
	oneForZero := newTestSwapCallback(cur, "gno.land/r/onbloc/bar.BAR", false, 10)

	tests := []struct {
		name     string
		callback func(cur realm, amount0Delta, amount1Delta int64, marker *pool.CallbackMarker) error
		amount0  int64
		amount1  int64
		marker   *pool.CallbackMarker
	}{
		{name: "missing pool marker", callback: zeroForOne, amount0: 1, amount1: -1},
		{name: "zero input delta", callback: zeroForOne, amount0: 0, amount1: -1, marker: marker},
		{name: "negative input delta", callback: zeroForOne, amount0: -1, amount1: 1, marker: marker},
		{name: "positive output delta", callback: zeroForOne, amount0: 1, amount1: 1, marker: marker},
		{name: "positive delta on wrong input side", callback: oneForZero, amount0: 1, amount1: -1, marker: marker},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			err := invokeTestSwapCallback(cur, swapCallbackPoolPath, tt.callback, tt.amount0, tt.amount1, tt.marker)
			uassert.ErrorContains(t, err, errInvalidSwapCallback)
		})
	}
}

func TestSwapCallbackEnforcesCumulativeInputBudget(cur realm, t *testing.T) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
	proxyAddress := Address()

	testing.SetRealm(testing.NewUserRealm(admin))
	foo.Transfer(cross(cur), proxyAddress, 10)

	callback := newTestSwapCallback(cur, swapCallbackFooPath, true, 10)
	marker := newTestPoolCallbackMarker()
	proxyBefore := foo.BalanceOf(proxyAddress)
	poolBefore := foo.BalanceOf(poolAddress)

	if err := invokeTestSwapCallback(cur, swapCallbackPoolPath, callback, 6, -5, marker); err != nil {
		t.Fatalf("first callback payment failed: %v", err)
	}

	uassert.Equal(t, proxyBefore-6, foo.BalanceOf(proxyAddress))
	uassert.Equal(t, poolBefore+6, foo.BalanceOf(poolAddress))

	err := invokeTestSwapCallback(cur, swapCallbackPoolPath, callback, 5, -4, marker)
	uassert.ErrorContains(t, err, errInvalidSwapCallback)
	uassert.Equal(t, proxyBefore-6, foo.BalanceOf(proxyAddress))
	uassert.Equal(t, poolBefore+6, foo.BalanceOf(poolAddress))

	if err := invokeTestSwapCallback(cur, swapCallbackPoolPath, callback, 4, -3, marker); err != nil {
		t.Fatalf("remaining callback budget was rejected: %v", err)
	}

	uassert.Equal(t, proxyBefore-10, foo.BalanceOf(proxyAddress))
	uassert.Equal(t, poolBefore+10, foo.BalanceOf(poolAddress))

	err = invokeTestSwapCallback(cur, swapCallbackPoolPath, callback, 1, -1, marker)
	uassert.ErrorContains(t, err, errInvalidSwapCallback)
	uassert.Equal(t, proxyBefore-10, foo.BalanceOf(proxyAddress))
	uassert.Equal(t, poolBefore+10, foo.BalanceOf(poolAddress))
}

func TestSwapCallbackPaysConfiguredReverseInputToken(cur realm, t *testing.T) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
	proxyAddress := Address()

	testing.SetRealm(testing.NewUserRealm(admin))
	bar.Transfer(cross(cur), proxyAddress, 7)

	callback := newTestSwapCallback(cur, "gno.land/r/onbloc/bar.BAR", false, 7)
	marker := newTestPoolCallbackMarker()
	proxyBefore := bar.BalanceOf(proxyAddress)
	poolBefore := bar.BalanceOf(poolAddress)
	fooBefore := foo.BalanceOf(proxyAddress)

	if err := invokeTestSwapCallback(cur, swapCallbackPoolPath, callback, -6, 7, marker); err != nil {
		t.Fatalf("reverse-direction callback payment failed: %v", err)
	}

	uassert.Equal(t, proxyBefore-7, bar.BalanceOf(proxyAddress))
	uassert.Equal(t, poolBefore+7, bar.BalanceOf(poolAddress))
	uassert.Equal(t, fooBefore, foo.BalanceOf(proxyAddress))
}
