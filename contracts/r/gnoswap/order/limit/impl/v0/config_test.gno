package impl

import (
	"testing"

	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
)

var limitConfigAdminAddr = access.MustGetAddress(prbac.ROLE_ADMIN.String())
var limitConfigGovernanceAddr, _ = access.GetAddress(prbac.ROLE_GOVERNANCE.String())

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

func TestSetDustThresholdBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	tests := []struct {
		name              string
		dustThreshold     int64
		wantDustThreshold int64
		expectedError     string
	}{
		{name: "zero disables refunds", dustThreshold: 0, wantDustThreshold: 0},
		{name: "positive raw-unit threshold", dustThreshold: 100, wantDustThreshold: 100},
		{name: "negative preserves policy", dustThreshold: -1, wantDustThreshold: 17, expectedError: errInvalidConfig},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestDustThreshold(cross(cur), implementation, 17)

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					setTestDustThreshold(cross(cur), implementation, tt.dustThreshold)
				})
			} else {
				setTestDustThreshold(cross(cur), implementation, tt.dustThreshold)
			}

			if got := orderStore.GetConfig().DustThreshold(); got != tt.wantDustThreshold {
				t.Fatalf("dust threshold after %s = %d, want %d", tt.name, got, tt.wantDustThreshold)
			}
		})
	}
}

func TestSetDustThresholdAllowsGovernance(cur realm, t *testing.T) {
	orderStore := newInitializedLimitOrderStore(cur)
	implementation := NewLimitOrderImpl(orderStore)

	testing.SetRealm(testing.NewUserRealm(limitConfigGovernanceAddr))
	setTestDustThreshold(cross(cur), implementation, 0)

	if got := orderStore.GetConfig().DustThreshold(); got != 0 {
		t.Fatalf("governance set dust threshold = %d, want 0", got)
	}
}

func TestConfigMutatorsRejectNonAdminWithoutChangingPolicy(cur realm, t *testing.T) {
	tests := []struct {
		name  string
		apply func(implementation *limitOrderImpl, rlm realm)
	}{
		{name: "execution fee rate", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestExecutionFeeRate(cross(rlm), implementation, 18)
		}},
		{name: "minimum making amount", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestMinMakingAmount(cross(rlm), implementation, 18)
		}},
		{name: "deadlines", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestOrderDeadlines(cross(rlm), implementation, 700, 86_400)
		}},
		{name: "cleanup batch size", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestMaxCleanupBatchSize(cross(rlm), implementation, 18)
		}},
		{name: "dust threshold", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestDustThreshold(cross(rlm), implementation, 18)
		}},
		{name: "maximum slippage", apply: func(implementation *limitOrderImpl, rlm realm) {
			setTestMaxSlippageBps(cross(rlm), implementation, 18)
		}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore).(*limitOrderImpl)

			testing.SetRealm(testing.NewUserRealm(limitConfigAdminAddr))
			setTestExecutionFeeRate(cross(cur), implementation, 17)
			setTestMinMakingAmount(cross(cur), implementation, 17)
			setTestOrderDeadlines(cross(cur), implementation, 600, 86_400)
			setTestMaxCleanupBatchSize(cross(cur), implementation, 17)
			setTestDustThreshold(cross(cur), implementation, 17)
			setTestMaxSlippageBps(cross(cur), implementation, 17)

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("limit-config-user")))
			uassert.AbortsContains(t, cur, "unauthorized", func() {
				tt.apply(implementation, cur)
			})

			config := orderStore.GetConfig()
			if config.ExecutionFeeRate() != 17 || config.MaxSlippageBps() != 17 || config.MinMakingAmount() != 17 || config.MinOrderDuration() != 600 || config.MaxOrderDuration() != 86_400 || config.MaxCleanupBatchSize() != 17 || config.DustThreshold() != 17 {
				t.Fatalf("non-admin config mutation changed policy")
			}
		})
	}
}

func TestLimitAdminConfigSettersRemainAvailableDuringHalts(cur realm, t *testing.T) {
	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	haltCases := []struct {
		name      string
		target    string
		operation string
	}{
		{name: "target execute", target: halt.TargetLimit, operation: halt.OperationExecute},
		{name: "target withdraw", target: halt.TargetLimit, operation: halt.OperationWithdraw},
		{name: "global execute", target: halt.TargetAll, operation: halt.OperationExecute},
		{name: "global withdraw", target: halt.TargetAll, operation: halt.OperationWithdraw},
	}

	for _, tt := range haltCases {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			wasTargetHalted, wasGlobalHalted := unitReadOrderHaltSwitch(cur, tt.target, tt.operation)

			unitSetOrderHalt(cur, tt.target, tt.operation, true)
			defer unitRestoreOrderHaltSwitches(cur, tt.target, tt.operation, wasTargetHalted, wasGlobalHalted)

			testing.SetRealm(testing.NewUserRealm(unitAdmin))
			lo.SetExecutionFeeRate(cross(cur), 21)
			lo.SetMinMakingAmount(cross(cur), 101)
			lo.SetDustThreshold(cross(cur), 101)
			lo.SetOrderDeadlines(cross(cur), 301, 2_592_001)
			lo.SetMaxCleanupBatchSize(cross(cur), 101)
			lo.SetMaxSlippageBps(cross(cur), 2500)
			uassert.Equal(t, int64(2500), lo.GetConfig().MaxSlippageBps())
			unitAssertLimitConfig(t, lo.GetConfig(), 21, 101, 101, 301, 2_592_001, 101)

			mutations := []struct {
				name  string
				apply func(cur realm)
			}{
				{name: "execution fee rate", apply: func(cur realm) { lo.SetExecutionFeeRate(cross(cur), 22) }},
				{name: "minimum making amount", apply: func(cur realm) { lo.SetMinMakingAmount(cross(cur), 102) }},
				{name: "dust threshold", apply: func(cur realm) { lo.SetDustThreshold(cross(cur), 102) }},
				{name: "deadlines", apply: func(cur realm) { lo.SetOrderDeadlines(cross(cur), 302, 2_592_002) }},
				{name: "cleanup batch size", apply: func(cur realm) { lo.SetMaxCleanupBatchSize(cross(cur), 102) }},
				{name: "maximum slippage", apply: func(cur realm) { lo.SetMaxSlippageBps(cross(cur), 2501) }},
			}

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("lim-cfg-user")))

			for _, mutation := range mutations {
				uassert.AbortsContains(t, cur, "unauthorized", func() { mutation.apply(cur) })
			}

			unitAssertLimitConfig(t, lo.GetConfig(), 21, 101, 101, 301, 2_592_001, 101)
			uassert.Equal(t, int64(2500), lo.GetConfig().MaxSlippageBps())
		})
	}
}

func TestLimitGovernanceCanUpdateEveryPublicSetting(cur realm, t *testing.T) {
	original := lo.GetConfig()
	defer unitRestoreConfig(cur, original)

	testing.SetRealm(testing.NewUserRealm(limitConfigGovernanceAddr))
	lo.SetExecutionFeeRate(cross(cur), 37)
	lo.SetMinMakingAmount(cross(cur), 333)
	lo.SetDustThreshold(cross(cur), 17)
	lo.SetOrderDeadlines(cross(cur), 60, 86400)
	lo.SetMaxCleanupBatchSize(cross(cur), 7)
	lo.SetMaxSlippageBps(cross(cur), 3000)
	uassert.Equal(t, int64(3000), lo.GetConfig().MaxSlippageBps())
	unitAssertLimitConfig(t, lo.GetConfig(), 37, 333, 17, 60, 86400, 7)
}
