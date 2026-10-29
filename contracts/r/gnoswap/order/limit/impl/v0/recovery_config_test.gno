package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
)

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
			}

			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("lim-cfg-user")))

			for _, mutation := range mutations {
				uassert.AbortsContains(t, cur, "unauthorized", func() { mutation.apply(cur) })
			}

			unitAssertLimitConfig(t, lo.GetConfig(), 21, 101, 101, 301, 2_592_001, 101)
		})
	}
}

func unitAssertLimitConfig(t *testing.T, config *plimit.Config, feeRate, minMaking, dust, minDuration, maxDuration, cleanupBatch int64) {
	uassert.Equal(t, feeRate, config.ExecutionFeeRate())
	uassert.Equal(t, minMaking, config.MinMakingAmount())
	uassert.Equal(t, dust, config.DustThreshold())
	uassert.Equal(t, minDuration, config.MinOrderDuration())
	uassert.Equal(t, maxDuration, config.MaxOrderDuration())
	uassert.Equal(t, cleanupBatch, config.MaxCleanupBatchSize())
}

// Target-local switch state is read with the global switch temporarily off so
// restoration does not turn an inherited global halt into a local halt.
func unitReadOrderHaltSwitch(cur realm, target, operation string) (bool, bool) {
	globalHalted := halt.IsHalted(halt.TargetAll, operation)
	if target == halt.TargetAll {
		return globalHalted, globalHalted
	}

	if globalHalted {
		unitSetOrderHalt(cur, halt.TargetAll, operation, false)
	}

	targetHalted := halt.IsHalted(target, operation)

	return targetHalted, globalHalted
}

func unitRestoreOrderHaltSwitches(cur realm, target, operation string, targetHalted, globalHalted bool) {
	unitSetOrderHalt(cur, target, operation, targetHalted)

	if target != halt.TargetAll {
		unitSetOrderHalt(cur, halt.TargetAll, operation, globalHalted)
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
	unitAssertLimitConfig(t, lo.GetConfig(), 37, 333, 17, 60, 86400, 7)
}
