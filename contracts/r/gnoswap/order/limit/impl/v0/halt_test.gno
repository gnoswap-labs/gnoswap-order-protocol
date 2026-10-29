package impl

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
	"gno.land/r/gnoswap/order/halt"
	lo "gno.land/r/gnoswap/order/limit"
)

// DCA covers guard precedence at entry points; Limit previously covered only
// successful fills under withdrawal halts in a standalone filetest.
func TestLimitHaltPrecedesAuthorizationAndInvalidArguments(cur realm, t *testing.T) {
	entries := []struct {
		name      string
		operation string
		call      func(cur realm)
	}{
		{name: "create before invalid terms", operation: halt.OperationExecute, call: func(cur realm) {
			lo.CreateOrder(cross(cur), "", "", 0, 0, 0, 0)
		}},
		{name: "execute before keeper and lookup", operation: halt.OperationExecute, call: func(cur realm) {
			lo.ExecuteOrder(cross(cur), ^uint64(0), -1, "", "")
		}},
		{name: "cancel before lookup and ownership", operation: halt.OperationWithdraw, call: func(cur realm) {
			lo.CancelOrder(cross(cur), ^uint64(0))
		}},
		{name: "cleanup before empty batch shortcut", operation: halt.OperationWithdraw, call: func(cur realm) {
			lo.CleanupExpiredOrders(cross(cur), 0, 0)
		}},
	}

	for _, target := range []string{halt.TargetLimit, halt.TargetAll} {
		for _, entry := range entries {
			t.Run(target+" / "+entry.name, func(cur realm, t *testing.T) {
				wasHalted := halt.IsHalted(target, entry.operation)

				unitSetOrderHalt(cur, target, entry.operation, true)
				defer unitSetOrderHalt(cur, target, entry.operation, wasHalted)

				orders, owners := lo.GetOrders().Size(), lo.GetOrdersByOwner().Size()

				testing.SetRealm(testing.NewUserRealm(unitBob))
				uassert.AbortsContains(t, cur, errHalted, func() { entry.call(cur) })
				uassert.Equal(t, orders, lo.GetOrders().Size())
				uassert.Equal(t, owners, lo.GetOrdersByOwner().Size())
			})
		}
	}
}

func unitSetOrderHalt(cur realm, target, operation string, halted bool) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	halt.SetHalted(cross(cur), target, operation, halted)
}
