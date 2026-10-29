package impl

import (
	"testing"
	"time"

	manager "gno.land/p/gnoswap/order/access/manager/v0"
	uassert "gno.land/p/nt/uassert/v0"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func TestLimitKeeperPolicyGuardsRealSettlement(cur realm, t *testing.T) {
	cases := []struct {
		name     string
		caller   address
		public   bool
		closed   bool
		grantDCA bool
		allowed  bool
	}{
		{name: "limit keeper fills", caller: unitKeeper, allowed: true},
		{name: "DCA role does not authorize Limit", caller: unitBob, grantDCA: true},
		{name: "administrator has no keeper bypass", caller: unitAdmin},
		{name: "public selector permits non-keeper", caller: unitBob, public: true, allowed: true},
		{name: "closed target rejects a keeper", caller: unitKeeper, closed: true},
	}

	for _, tt := range cases {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			unitPrepare(cur)

			config := lo.GetConfig()
			defer unitRestoreConfig(cur, config)

			lo.SetExecutionFeeRate(cross(cur), 0)

			role := keeper.GetTargetFunctionRole(keeper.LimitTarget, keeper.SelectorExecuteOrder)

			closed := keeper.IsTargetClosed(keeper.LimitTarget)
			defer unitRestoreKeeperPolicy(cur, role, closed)

			keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, keeper.LimitKeeperRole)

			if tt.public {
				keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, manager.PublicRole)
			}

			if tt.grantDCA {
				keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, unitBob)
				defer unitRevokeDCARole(cur)
			}

			keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, tt.closed)
			id := unitCreate(cur, unitAlice, 1000, 500, time.Now().Unix()+3600)
			ownerIn, ownerOut := foo.BalanceOf(unitAlice), bar.BalanceOf(unitAlice)
			escrow := foo.BalanceOf(lo.Address())

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if !tt.allowed {
				uassert.AbortsContains(t, cur, errNotKeeper, func() {
					lo.ExecuteOrder(cross(cur), id, 1000, unitRoute, "100")
				})
				uassert.Equal(t, int64(0), lo.GetOrder(id).FilledInput())
				uassert.Equal(t, ownerIn, foo.BalanceOf(unitAlice))
				uassert.Equal(t, ownerOut, bar.BalanceOf(unitAlice))
				uassert.Equal(t, escrow, foo.BalanceOf(lo.Address()))
				testing.SetRealm(testing.NewUserRealm(unitAlice))
				uassert.Equal(t, int64(1000), lo.CancelOrder(cross(cur), id))

				return
			}

			input, output := lo.ExecuteOrder(cross(cur), id, 1000, unitRoute, "100")
			unitLastPoolTime = time.Now().Unix()

			uassert.Equal(t, int64(1000), input)
			uassert.Equal(t, ownerIn, foo.BalanceOf(unitAlice))
			uassert.Equal(t, ownerOut+output, bar.BalanceOf(unitAlice))
			uassert.Equal(t, escrow-1000, foo.BalanceOf(lo.Address()))
			uassert.True(t, lo.GetOrder(id) == nil, "settlement removes the order")
		})
	}
}

func TestLimitKeeperCheckPrecedesOrderLookup(cur realm, t *testing.T) {
	for _, tt := range []struct {
		name   string
		caller address
		error  string
	}{
		{name: "outsider", caller: unitBob, error: errNotKeeper},
		{name: "keeper", caller: unitKeeper, error: errOrderNotFound},
	} {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			unitPrepare(cur)
			testing.SetRealm(testing.NewUserRealm(tt.caller))
			uassert.AbortsContains(t, cur, tt.error, func() {
				lo.ExecuteOrder(cross(cur), ^uint64(0), 0, "", "")
			})
		})
	}
}

func unitRestoreKeeperPolicy(cur realm, role manager.RoleId, closed bool) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, role)
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, closed)
}

func unitRevokeDCARole(cur realm) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, unitBob)
}
