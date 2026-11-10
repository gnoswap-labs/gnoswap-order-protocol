package impl

import (
	"math"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/onbloc/bar"
)

func TestSetExecutionFeeRate(cur realm, t *testing.T) {
	tests := []struct {
		name             string
		caller           address
		executionFeeRate int64
		expectedError    string
	}{
		{name: "admin sets a rate", caller: testAdminAddr, executionFeeRate: 30},
		{name: "admin sets zero", caller: testAdminAddr, executionFeeRate: 0},
		{name: "admin sets the maximum", caller: testAdminAddr, executionFeeRate: pdca.MaxExecutionFeeRate},
		{name: "not admin or governance", caller: testAliceAddr, executionFeeRate: 30, expectedError: "unauthorized"},
		{name: "negative", caller: testAdminAddr, executionFeeRate: -1, expectedError: errInvalidExecutionFeeRate},
		{name: "above the maximum", caller: testAdminAddr, executionFeeRate: pdca.MaxExecutionFeeRate + 1, expectedError: errInvalidExecutionFeeRate},
		{name: "out of range names the bounds", caller: testAdminAddr, executionFeeRate: math.MaxInt64, expectedError: "must be in [0, 1000]"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetExecutionFeeRate(7)

			call := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) { d.SetExecutionFeeRate(0, rlm, tt.executionFeeRate) })
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, call)
				uassert.Equal(t, int64(7), d.store.GetConfig().ExecutionFeeRate())

				return
			}

			call()
			uassert.Equal(t, tt.executionFeeRate, d.store.GetConfig().ExecutionFeeRate())
		})
	}
}

func TestCollectExecutionFee(cur realm, t *testing.T) {
	tests := []struct {
		name               string
		pendingAmount      int64
		executionFeeAmount int64
		halted             bool
		expectedForwarded  int64
		expectedPending    int64
	}{
		{name: "nothing to collect", pendingAmount: 0, executionFeeAmount: 0, expectedForwarded: 0, expectedPending: 0},
		{name: "forwards the fee", pendingAmount: 0, executionFeeAmount: 50, expectedForwarded: 50, expectedPending: 0},
		{name: "forwards the pending fee with the new one", pendingAmount: 30, executionFeeAmount: 50, expectedForwarded: 80, expectedPending: 0},
		{name: "forwards the pending fee alone", pendingAmount: 30, executionFeeAmount: 0, expectedForwarded: 30, expectedPending: 0},
		{name: "holds the fee while halted", pendingAmount: 0, executionFeeAmount: 50, halted: true, expectedForwarded: 0, expectedPending: 50},
		{name: "adds to the pending fee while halted", pendingAmount: 30, executionFeeAmount: 50, halted: true, expectedForwarded: 0, expectedPending: 80},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			testing.SetRealm(testing.NewUserRealm(testAdminAddr))
			bar.Transfer(cross(cur), testEscrowAddr, tt.pendingAmount+tt.executionFeeAmount)

			if tt.pendingAmount > 0 {
				d.store.GetPendingExecutionFees().Set(testBarPath, tt.pendingAmount)
			}

			setHalted(cur, tt.halted)
			defer setHalted(cur, false)

			feeRealmBefore := bar.BalanceOf(testProtocolFeeAddr)

			forwarded, pending := int64(-1), int64(-1)

			callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
				forwarded, pending = d.collectExecutionFee(0, rlm, testBarPath, tt.executionFeeAmount)
			})

			uassert.Equal(t, tt.expectedForwarded, forwarded)
			uassert.Equal(t, tt.expectedPending, pending)
			uassert.Equal(t, tt.expectedPending, d.GetPendingExecutionFeeAmount(testBarPath))
			// A forwarded token keeps its entry at zero, so the next payout
			// does not pay its storage again.
			uassert.Equal(t, tt.pendingAmount > 0 || tt.expectedPending > 0, d.store.GetPendingExecutionFees().Has(testBarPath))
			uassert.Equal(t, tt.expectedForwarded, bar.BalanceOf(testProtocolFeeAddr)-feeRealmBefore)
			uassert.Equal(t, int64(0), bar.Allowance(testEscrowAddr, testProtocolFeeAddr))
		})
	}
}

func TestCollectExecutionFeeOverflow(cur realm, t *testing.T) {
	d := newTestDCAOrder(cur)
	d.store.GetPendingExecutionFees().Set(testBarPath, int64(math.MaxInt64))

	uassert.PanicsContains(t, cur, "int64 addition overflow", func() {
		d.collectExecutionFee(0, cur, testBarPath, 1)
	})
}

func TestGetPendingExecutionFeeAmount(cur realm, t *testing.T) {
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
			d.store.GetPendingExecutionFees().Set(testBarPath, int64(42))

			uassert.Equal(t, tt.expected, d.GetPendingExecutionFeeAmount(tt.tokenPath))
			uassert.Equal(t, tt.expected, getPendingExecutionFeeAmount(d.store.GetPendingExecutionFees(), tt.tokenPath))
		})
	}
}
