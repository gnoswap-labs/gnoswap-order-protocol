package impl

import (
	"chain"
	"testing"
	"time"

	uassert "gno.land/p/nt/uassert/v0"
	lo "gno.land/r/gnoswap/order/limit"
)

func TestLimitMutatorsRejectAttachedNativeCoinsBeforeChangingState(cur realm, t *testing.T) {
	unitPrepare(cur)
	id := unitCreate(cur, unitAlice, 1000, 100, time.Now().Unix()+3600)

	originalSend := testing.GetContext().OriginSend
	defer testing.SetOriginSend(originalSend)

	config := lo.GetConfig()

	entries := []struct {
		name   string
		caller address
		call   func(cur realm)
	}{
		{name: "create", caller: unitAlice, call: func(cur realm) {
			lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 1000, 100, 0, time.Now().Unix()+3600)
		}},
		{name: "execute", caller: unitKeeper, call: func(cur realm) { lo.ExecuteOrder(cross(cur), id, 400, unitRoute, "100") }},
		{name: "cancel", caller: unitAlice, call: func(cur realm) { lo.CancelOrder(cross(cur), id) }},
		{name: "cleanup", caller: unitBob, call: func(cur realm) { lo.CleanupExpiredOrders(cross(cur), 0, 10) }},
		{name: "execution fee", caller: unitAdmin, call: func(cur realm) { lo.SetExecutionFeeRate(cross(cur), 37) }},
		{name: "minimum making", caller: unitAdmin, call: func(cur realm) { lo.SetMinMakingAmount(cross(cur), 999) }},
		{name: "dust", caller: unitAdmin, call: func(cur realm) { lo.SetDustThreshold(cross(cur), 999) }},
		{name: "deadlines", caller: unitAdmin, call: func(cur realm) { lo.SetOrderDeadlines(cross(cur), 1, 999) }},
		{name: "cleanup batch", caller: unitAdmin, call: func(cur realm) { lo.SetMaxCleanupBatchSize(cross(cur), 9) }},
	}
	for _, entry := range entries {
		t.Run(entry.name, func(cur realm, t *testing.T) {
			before := unitReadSettlement(id, unitAlice)

			testing.SetRealm(testing.NewUserRealm(entry.caller))
			testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
			uassert.AbortsContains(t, cur, "GNOSWAP-COMMON-002", func() { entry.call(cur) })
			testing.SetOriginSend(nil)
			unitAssertSettlementUnchanged(t, before, id, unitAlice)
			unitAssertLimitConfig(t, lo.GetConfig(), config.ExecutionFeeRate(), config.MinMakingAmount(), config.DustThreshold(), config.MinOrderDuration(), config.MaxOrderDuration(), config.MaxCleanupBatchSize())
		})
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(1000), lo.CancelOrder(cross(cur), id))
}
