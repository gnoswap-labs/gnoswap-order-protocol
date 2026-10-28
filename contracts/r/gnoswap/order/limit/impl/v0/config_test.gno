package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
)

var limitConfigAdminAddr = access.MustGetAddress(prbac.ROLE_ADMIN.String())
var limitConfigGovernanceAddr, _ = access.GetAddress(prbac.ROLE_GOVERNANCE.String())

func TestSetProtocolFeeRateBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	uassert.True(t, limitConfigGovernanceAddr.IsValid(), "the governance role must be set")
	uassert.NotEqual(t, limitConfigAdminAddr, limitConfigGovernanceAddr)

	tests := []struct {
		name                string
		caller              address
		protocolFeeRate     int64
		wantProtocolFeeRate int64
		expectedError       string
	}{
		{name: "zero fee", caller: limitConfigAdminAddr, protocolFeeRate: 0, wantProtocolFeeRate: 0},
		{name: "maximum fee by governance", caller: limitConfigGovernanceAddr, protocolFeeRate: plimit.MaxProtocolFeeRate, wantProtocolFeeRate: plimit.MaxProtocolFeeRate},
		{name: "negative fee preserves policy", caller: limitConfigAdminAddr, protocolFeeRate: -1, wantProtocolFeeRate: 17, expectedError: errInvalidProtocolFeeRate},
		{name: "fee above limit preserves policy", caller: limitConfigGovernanceAddr, protocolFeeRate: plimit.MaxProtocolFeeRate + 1, wantProtocolFeeRate: 17, expectedError: errInvalidProtocolFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestProtocolFeeRate(cross(cur), implementation, 17)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestProtocolFeeRate(cross(cur), implementation, tt.protocolFeeRate)
				})
			} else {
				setTestProtocolFeeRate(cross(cur), implementation, tt.protocolFeeRate)
			}

			if got := orderStore.GetConfig().ProtocolFeeRate(); got != tt.wantProtocolFeeRate {
				t.Fatalf("protocol fee rate after %s = %d, want %d", tt.name, got, tt.wantProtocolFeeRate)
			}
		})
	}
}

func TestSetOrderDeadlinesBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		minDuration   int64
		maxDuration   int64
		wantMin       int64
		wantMax       int64
		expectedError string
	}{
		{name: "one minute range", minDuration: 60, maxDuration: 60, wantMin: 60, wantMax: 60},
		{name: "ninety day maximum", minDuration: 60, maxDuration: 7_776_000, wantMin: 60, wantMax: 7_776_000},
		{name: "zero minimum preserves policy", minDuration: 0, maxDuration: 86_400, wantMin: 600, wantMax: 86_400, expectedError: errInvalidConfig},
		{name: "negative minimum preserves policy", minDuration: -1, maxDuration: 86_400, wantMin: 600, wantMax: 86_400, expectedError: errInvalidConfig},
		{name: "zero maximum preserves policy", minDuration: 600, maxDuration: 0, wantMin: 600, wantMax: 86_400, expectedError: errInvalidConfig},
		{name: "negative maximum preserves policy", minDuration: 600, maxDuration: -1, wantMin: 600, wantMax: 86_400, expectedError: errInvalidConfig},
		{name: "inverted range preserves policy", minDuration: 601, maxDuration: 600, wantMin: 600, wantMax: 86_400, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestOrderDeadlines(cross(cur), implementation, 600, 86_400)

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestOrderDeadlines(cross(cur), implementation, tt.minDuration, tt.maxDuration)
				})
			} else {
				setTestOrderDeadlines(cross(cur), implementation, tt.minDuration, tt.maxDuration)
			}

			config := orderStore.GetConfig()
			if config.MinOrderDuration() != tt.wantMin || config.MaxOrderDuration() != tt.wantMax {
				t.Fatalf("deadlines after %s = (%d, %d), want (%d, %d)", tt.name, config.MinOrderDuration(), config.MaxOrderDuration(), tt.wantMin, tt.wantMax)
			}
		})
	}
}

func TestSetMaxCleanupBatchSizeBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	tests := []struct {
		name                    string
		maxCleanupBatchSize     int64
		wantMaxCleanupBatchSize int64
		expectedError           string
	}{
		{name: "minimum batch size", maxCleanupBatchSize: 1, wantMaxCleanupBatchSize: 1},
		{name: "maximum batch size", maxCleanupBatchSize: 500, wantMaxCleanupBatchSize: 500},
		{name: "zero batch size preserves policy", maxCleanupBatchSize: 0, wantMaxCleanupBatchSize: 17, expectedError: errInvalidConfig},
		{name: "batch size above limit preserves policy", maxCleanupBatchSize: 501, wantMaxCleanupBatchSize: 17, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestMaxCleanupBatchSize(cross(cur), implementation, 17)

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestMaxCleanupBatchSize(cross(cur), implementation, tt.maxCleanupBatchSize)
				})
			} else {
				setTestMaxCleanupBatchSize(cross(cur), implementation, tt.maxCleanupBatchSize)
			}

			if got := orderStore.GetConfig().MaxCleanupBatchSize(); got != tt.wantMaxCleanupBatchSize {
				t.Fatalf("max cleanup batch size after %s = %d, want %d", tt.name, got, tt.wantMaxCleanupBatchSize)
			}
		})
	}
}

func TestConfigMutatorsRejectNonAdminWithoutChangingPolicy(cur realm, t *testing.T) {
	tests := []struct {
		name  string
		apply func(implementation *limitOrderImpl, rlm realm)
	}{
		{name: "protocol fee rate", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestProtocolFeeRate(cross(rlm), implementation, 18)
		}},
		{name: "deadlines", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestOrderDeadlines(cross(rlm), implementation, 700, 86_400)
		}},
		{name: "cleanup batch size", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestMaxCleanupBatchSize(cross(rlm), implementation, 18)
		}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestProtocolFeeRate(cross(cur), implementation, 17)
			setTestOrderDeadlines(cross(cur), implementation, 600, 86_400)
			setTestMaxCleanupBatchSize(cross(cur), implementation, 17)

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("limit-config-user")))
			uassert.AbortsContains(t, cur, "unauthorized", func() {
				tt.apply(implementation, cur)
			})

			config := orderStore.GetConfig()
			if config.ProtocolFeeRate() != 17 || config.MinOrderDuration() != 600 || config.MaxOrderDuration() != 86_400 || config.MaxCleanupBatchSize() != 17 {
				t.Fatalf("non-admin config mutation changed policy")
			}
		})
	}
}
