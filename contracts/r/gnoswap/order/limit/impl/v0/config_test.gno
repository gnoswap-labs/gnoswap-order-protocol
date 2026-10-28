package impl

import (
	"testing"

	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
)

var limitConfigAdminAddr = access.MustGetAddress(prbac.ROLE_ADMIN.String())

func TestSetExecutionFeeBpsBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		feeBps        int64
		wantFeeBps    int64
		expectedError string
	}{
		{name: "zero fee", feeBps: 0, wantFeeBps: 0},
		{name: "maximum fee", feeBps: 50, wantFeeBps: 50},
		{name: "negative fee preserves policy", feeBps: -1, wantFeeBps: 17, expectedError: errInvalidConfig},
		{name: "fee above limit preserves policy", feeBps: 51, wantFeeBps: 17, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestExecutionFeeBps(cross(cur), implementation, 17)

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestExecutionFeeBps(cross(cur), implementation, tt.feeBps)
				})
			} else {
				setTestExecutionFeeBps(cross(cur), implementation, tt.feeBps)
			}

			if got := orderStore.GetConfig().ExecutionFeeBps(); got != tt.wantFeeBps {
				t.Fatalf("execution fee after %s = %d, want %d", tt.name, got, tt.wantFeeBps)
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
		{name: "minimum duration boundary", minDuration: 300, maxDuration: 300, wantMin: 300, wantMax: 300},
		{name: "maximum duration boundary", minDuration: 300, maxDuration: 2_592_000, wantMin: 300, wantMax: 2_592_000},
		{name: "below minimum preserves policy", minDuration: 299, maxDuration: 86_400, wantMin: 600, wantMax: 86_400, expectedError: errInvalidConfig},
		{name: "above maximum preserves policy", minDuration: 600, maxDuration: 2_592_001, wantMin: 600, wantMax: 86_400, expectedError: errInvalidConfig},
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

func TestSetMaxCleanupBatchBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		maxOrders     int64
		wantMaxOrders int64
		expectedError string
	}{
		{name: "minimum batch", maxOrders: 1, wantMaxOrders: 1},
		{name: "maximum batch", maxOrders: 500, wantMaxOrders: 500},
		{name: "zero batch preserves policy", maxOrders: 0, wantMaxOrders: 17, expectedError: errInvalidConfig},
		{name: "batch above limit preserves policy", maxOrders: 501, wantMaxOrders: 17, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestMaxCleanupBatch(cross(cur), implementation, 17)

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestMaxCleanupBatch(cross(cur), implementation, tt.maxOrders)
				})
			} else {
				setTestMaxCleanupBatch(cross(cur), implementation, tt.maxOrders)
			}

			if got := orderStore.GetConfig().MaxCleanupBatch(); got != tt.wantMaxOrders {
				t.Fatalf("max cleanup batch after %s = %d, want %d", tt.name, got, tt.wantMaxOrders)
			}
		})
	}
}

func TestConfigMutatorsRejectNonAdminWithoutChangingPolicy(cur realm, t *testing.T) {
	tests := []struct {
		name  string
		apply func(implementation *limitOrderImpl, rlm realm)
	}{
		{name: "execution fee", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestExecutionFeeBps(cross(rlm), implementation, 18)
		}},
		{name: "deadlines", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestOrderDeadlines(cross(rlm), implementation, 700, 86_400)
		}},
		{name: "cleanup batch", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestMaxCleanupBatch(cross(rlm), implementation, 18)
		}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestExecutionFeeBps(cross(cur), implementation, 17)
			setTestOrderDeadlines(cross(cur), implementation, 600, 86_400)
			setTestMaxCleanupBatch(cross(cur), implementation, 17)

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("limit-config-user")))
			uassert.AbortsContains(t, cur, "unauthorized", func() {
				tt.apply(implementation, cur)
			})

			config := orderStore.GetConfig()
			if config.ExecutionFeeBps() != 17 || config.MinOrderDuration() != 600 || config.MaxOrderDuration() != 86_400 || config.MaxCleanupBatch() != 17 {
				t.Fatalf("non-admin config mutation changed policy")
			}
		})
	}
}
