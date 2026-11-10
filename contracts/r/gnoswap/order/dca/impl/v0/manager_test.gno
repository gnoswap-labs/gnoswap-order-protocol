package impl

import (
	"testing"

	"gno.land/p/gnoswap/order/access/manager/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/keeper"
)

// restrictManagerSettings assigns the manager setting selector on the proxy
// path to DCAManagerRole, as the keeper realm does at deployment.
func restrictManagerSettings(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRoles(
		cross(cur),
		testEscrowPath,
		[]manager.Selector{keeper.SelectorSetTokenMinAmountPerExecution},
		keeper.DCAManagerRole,
	)
}

func grantTestKeeper(cur realm, role manager.RoleId) {
	if role == manager.AdminRole {
		return
	}

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.GrantRole(cross(cur), role, testKeeperAddr)
}

func TestSetTokenMinAmountPerExecution(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		caller        address
		grant         manager.RoleId
		before        int64 // token minimum before the call, 0 for none
		tokenPath     string
		amount        int64
		expected      int64
		expectedError string
	}{
		{name: "admin sets a minimum", caller: testAdminAddr, tokenPath: testFooPath, amount: 5_000, expected: 5_000},
		{name: "dca manager sets a minimum", caller: testKeeperAddr, grant: keeper.DCAManagerRole, tokenPath: testFooPath, amount: 5_000, expected: 5_000},
		{name: "dca manager updates a minimum", caller: testKeeperAddr, grant: keeper.DCAManagerRole, before: 1_000, tokenPath: testFooPath, amount: 5_000, expected: 5_000},
		{name: "zero removes the minimum", caller: testAdminAddr, before: 1_000, tokenPath: testFooPath, amount: 0, expected: 0},
		{name: "dca keeper is rejected", caller: testKeeperAddr, grant: keeper.DCAKeeperRole, tokenPath: testFooPath, amount: 5_000, expectedError: errNotKeeper},
		{name: "non-manager is rejected", caller: testMalloryAddr, tokenPath: testFooPath, amount: 5_000, expectedError: errNotKeeper},
		{name: "negative amount", caller: testAdminAddr, tokenPath: testFooPath, amount: -1, expectedError: errInvalidConfig},
		{name: "unregistered token", caller: testAdminAddr, tokenPath: "gno.land/r/unknown/token", amount: 5_000, expectedError: errInvalidToken},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			if tt.before > 0 {
				d.store.GetTokenMinAmountsPerExecution().Set(tt.tokenPath, tt.before)
			}

			restrictManagerSettings(cur)
			grantTestKeeper(cur, tt.grant)

			set := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) {
					d.SetTokenMinAmountPerExecution(0, rlm, tt.tokenPath, tt.amount)
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, set)
				uassert.Equal(t, tt.before, d.GetTokenMinAmountPerExecution(tt.tokenPath))
			} else {
				set()
				uassert.Equal(t, tt.expected, d.GetTokenMinAmountPerExecution(tt.tokenPath))
			}

			resetWhitelistWiring(cur)
		})
	}
}

func TestCreateOrderAppliesTokenMinAmountPerExecution(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		globalMin     int64
		tokenMin      int64 // 0 for none
		amount        int64
		expectedMin   int64
		expectedError string
	}{
		{name: "global minimum without a token minimum", globalMin: 100, amount: 100, expectedMin: 100},
		{name: "token minimum above the global one", globalMin: 100, tokenMin: 1_000, amount: 1_000, expectedMin: 1_000},
		{name: "below the token minimum", globalMin: 100, tokenMin: 1_000, amount: 999, expectedMin: 1_000, expectedError: errInvalidAmount},
		{name: "token minimum cannot lower the global one", globalMin: 1_000, tokenMin: 100, amount: 999, expectedMin: 1_000, expectedError: errInvalidAmount},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetMinAmountPerExecution(tt.globalMin)

			if tt.tokenMin > 0 {
				d.store.GetTokenMinAmountsPerExecution().Set(testFooPath, tt.tokenMin)
			}

			uassert.Equal(t, tt.expectedMin, d.GetMinAmountPerExecution(testFooPath))
			uassert.Equal(t, tt.globalMin, d.GetMinAmountPerExecution(testBarPath))

			fund(cur, testAliceAddr, tt.amount)

			create := func() {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) {
					d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, tt.amount, 1)
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, create)
				uassert.Equal(t, 0, d.store.GetOrders().Size())

				return
			}

			create()
			uassert.Equal(t, 1, d.store.GetOrders().Size())
		})
	}
}
