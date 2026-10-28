package impl

import (
	"math"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/onbloc/bar"
)

func TestSetProtocolFeeRate(cur realm, t *testing.T) {
	tests := []struct {
		name            string
		caller          address
		protocolFeeRate int64
		expectedError   string
	}{
		{name: "admin sets a rate", caller: testAdminAddr, protocolFeeRate: 30},
		{name: "admin sets zero", caller: testAdminAddr, protocolFeeRate: 0},
		{name: "admin sets the maximum", caller: testAdminAddr, protocolFeeRate: pdca.MaxProtocolFeeRate},
		{name: "not admin or governance", caller: testAliceAddr, protocolFeeRate: 30, expectedError: "unauthorized"},
		{name: "negative", caller: testAdminAddr, protocolFeeRate: -1, expectedError: errInvalidProtocolFeeRate},
		{name: "above the maximum", caller: testAdminAddr, protocolFeeRate: pdca.MaxProtocolFeeRate + 1, expectedError: errInvalidProtocolFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetProtocolFeeRate(7)

			call := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) { d.SetProtocolFeeRate(0, rlm, tt.protocolFeeRate) })
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, call)
				uassert.Equal(t, int64(7), d.store.GetConfig().ProtocolFeeRate())

				return
			}

			call()
			uassert.Equal(t, tt.protocolFeeRate, d.store.GetConfig().ProtocolFeeRate())
		})
	}
}

func TestCollectProtocolFee(cur realm, t *testing.T) {
	tests := []struct {
		name              string
		pendingAmount     int64
		protocolFeeAmount int64
		halted            bool
		expectedForwarded int64
		expectedPending   int64
	}{
		{name: "nothing to collect", pendingAmount: 0, protocolFeeAmount: 0, expectedForwarded: 0, expectedPending: 0},
		{name: "forwards the fee", pendingAmount: 0, protocolFeeAmount: 50, expectedForwarded: 50, expectedPending: 0},
		{name: "forwards the pending fee with the new one", pendingAmount: 30, protocolFeeAmount: 50, expectedForwarded: 80, expectedPending: 0},
		{name: "forwards the pending fee alone", pendingAmount: 30, protocolFeeAmount: 0, expectedForwarded: 30, expectedPending: 0},
		{name: "holds the fee while halted", pendingAmount: 0, protocolFeeAmount: 50, halted: true, expectedForwarded: 0, expectedPending: 50},
		{name: "adds to the pending fee while halted", pendingAmount: 30, protocolFeeAmount: 50, halted: true, expectedForwarded: 0, expectedPending: 80},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			testing.SetRealm(testing.NewUserRealm(testAdminAddr))
			bar.Transfer(cross(cur), testImplAddr, tt.pendingAmount+tt.protocolFeeAmount)

			if tt.pendingAmount > 0 {
				d.store.GetPendingProtocolFees().Set(testBarPath, tt.pendingAmount)
			}

			setHalted(cur, tt.halted)
			defer setHalted(cur, false)

			feeRealmBefore := bar.BalanceOf(testProtocolFeeAddr)

			forwarded, pending := int64(-1), int64(-1)

			callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
				forwarded, pending = d.collectProtocolFee(0, rlm, testBarPath, tt.protocolFeeAmount)
			})

			uassert.Equal(t, tt.expectedForwarded, forwarded)
			uassert.Equal(t, tt.expectedPending, pending)
			uassert.Equal(t, tt.expectedPending, d.GetPendingProtocolFeeAmount(testBarPath))
			uassert.Equal(t, tt.expectedPending > 0, d.store.GetPendingProtocolFees().Has(testBarPath))
			uassert.Equal(t, tt.expectedForwarded, bar.BalanceOf(testProtocolFeeAddr)-feeRealmBefore)
			uassert.Equal(t, int64(0), bar.Allowance(testImplAddr, testProtocolFeeAddr))
		})
	}
}

func TestCollectProtocolFeeOverflow(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)
	d.store.GetPendingProtocolFees().Set(testBarPath, int64(math.MaxInt64))

	uassert.PanicsContains(t, cur, "int64 addition overflow", func() {
		d.collectProtocolFee(0, cur, testBarPath, 1)
	})
}

func TestGetPendingProtocolFeeAmount(cur realm, t *testing.T) {
	tests := []struct {
		name      string
		tokenPath string
		expected  int64
	}{
		{name: "pending token", tokenPath: testBarPath, expected: 42},
		{name: "other token", tokenPath: testFooPath, expected: 0},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetPendingProtocolFees().Set(testBarPath, int64(42))

			uassert.Equal(t, tt.expected, d.GetPendingProtocolFeeAmount(tt.tokenPath))
			uassert.Equal(t, tt.expected, getPendingProtocolFeeAmount(d.store.GetPendingProtocolFees(), tt.tokenPath))
		})
	}
}
