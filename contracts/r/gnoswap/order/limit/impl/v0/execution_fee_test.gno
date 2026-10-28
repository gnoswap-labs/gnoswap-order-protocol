package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

func TestSetExecutionFeeRateBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	uassert.True(t, limitConfigGovernanceAddr.IsValid(), "the governance role must be set")
	uassert.NotEqual(t, limitConfigAdminAddr, limitConfigGovernanceAddr)

	tests := []struct {
		name                 string
		caller               address
		executionFeeRate     int64
		wantExecutionFeeRate int64
		expectedError        string
	}{
		{name: "zero fee", caller: limitConfigAdminAddr, executionFeeRate: 0, wantExecutionFeeRate: 0},
		{name: "maximum fee by governance", caller: limitConfigGovernanceAddr, executionFeeRate: plimit.MaxExecutionFeeRate, wantExecutionFeeRate: plimit.MaxExecutionFeeRate},
		{name: "negative fee preserves policy", caller: limitConfigAdminAddr, executionFeeRate: -1, wantExecutionFeeRate: 17, expectedError: errInvalidExecutionFeeRate},
		{name: "fee above limit preserves policy", caller: limitConfigGovernanceAddr, executionFeeRate: plimit.MaxExecutionFeeRate + 1, wantExecutionFeeRate: 17, expectedError: errInvalidExecutionFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestExecutionFeeRate(cross(cur), implementation, 17)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestExecutionFeeRate(cross(cur), implementation, tt.executionFeeRate)
				})
			} else {
				setTestExecutionFeeRate(cross(cur), implementation, tt.executionFeeRate)
			}

			if got := orderStore.GetConfig().ExecutionFeeRate(); got != tt.wantExecutionFeeRate {
				t.Fatalf("execution fee rate after %s = %d, want %d", tt.name, got, tt.wantExecutionFeeRate)
			}
		})
	}
}
