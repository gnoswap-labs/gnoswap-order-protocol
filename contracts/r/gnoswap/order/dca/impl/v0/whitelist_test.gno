package impl

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/gnoswap/order/access/manager/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/keeper"
	pool "gno.land/r/gnoswap/pool"
)

// restrictWhitelist assigns the whitelist selectors on the implementation
// path to role, as the keeper realm does on the proxy path at deployment.
func restrictWhitelist(cur realm, role manager.RoleId) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRoles(
		cross(cur),
		testEscrowPath,
		[]manager.Selector{keeper.SelectorAddWhitelistedPool, keeper.SelectorRemoveWhitelistedPool},
		role,
	)
}

// resetWhitelistWiring clears the memberships the whitelist tests set.
func resetWhitelistWiring(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, testKeeperAddr)
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, testKeeperAddr)
	keeper.RevokeRole(cross(cur), keeper.DCAManagerRole, testKeeperAddr)
}

func TestAddWhitelistedPool(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	missingPool := pool.GetPoolPath(testFooPath, testBazPath, testFee500)

	tests := []struct {
		name          string
		caller        address
		grant         manager.RoleId // role granted to testKeeperAddr, AdminRole (zero) for none
		whitelisted   []string       // whitelist before the call
		poolPath      string
		expectedError string
	}{
		{name: "admin adds a pool", caller: testAdminAddr, poolPath: shallowPool},
		{name: "dca manager adds a pool", caller: testKeeperAddr, grant: keeper.DCAManagerRole, poolPath: shallowPool},
		{name: "dca keeper is rejected", caller: testKeeperAddr, grant: keeper.DCAKeeperRole, poolPath: shallowPool, expectedError: errNotKeeper},
		{name: "non-manager is rejected", caller: testMalloryAddr, poolPath: shallowPool, expectedError: errNotKeeper},
		{name: "limit keeper is rejected", caller: testKeeperAddr, grant: keeper.LimitKeeperRole, poolPath: shallowPool, expectedError: errNotKeeper},
		{name: "missing pool", caller: testAdminAddr, poolPath: missingPool, expectedError: errInvalidWhitelistedPool},
		{name: "empty pool path", caller: testAdminAddr, poolPath: "", expectedError: errInvalidWhitelistedPool},
		{name: "already whitelisted", caller: testAdminAddr, whitelisted: []string{shallowPool}, poolPath: shallowPool, expectedError: errInvalidWhitelistedPool},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrderWithoutWhitelist(cur)
			for _, poolPath := range tt.whitelisted {
				d.store.GetWhitelistedPools().Set(poolPath, true)
			}

			restrictWhitelist(cur, keeper.DCAManagerRole)

			if tt.grant != manager.AdminRole {
				keeper.GrantRole(cross(cur), tt.grant, testKeeperAddr)
			}

			add := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) { d.AddWhitelistedPool(0, rlm, tt.poolPath) })
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, add)
				uassert.Equal(t, len(tt.whitelisted), d.store.GetWhitelistedPools().Size())
			} else {
				add()
				uassert.True(t, d.IsWhitelistedPool(tt.poolPath))
			}

			resetWhitelistWiring(cur)
		})
	}
}

func TestRemoveWhitelistedPool(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")

	tests := []struct {
		name          string
		caller        address
		grant         manager.RoleId
		poolPath      string
		expectedError string
	}{
		{name: "admin removes a pool", caller: testAdminAddr, poolPath: shallowPool},
		{name: "dca manager removes a pool", caller: testKeeperAddr, grant: keeper.DCAManagerRole, poolPath: shallowPool},
		{name: "dca keeper is rejected", caller: testKeeperAddr, grant: keeper.DCAKeeperRole, poolPath: shallowPool, expectedError: errNotKeeper},
		{name: "non-manager is rejected", caller: testMalloryAddr, poolPath: shallowPool, expectedError: errNotKeeper},
		{name: "limit keeper is rejected", caller: testKeeperAddr, grant: keeper.LimitKeeperRole, poolPath: shallowPool, expectedError: errNotKeeper},
		{name: "not whitelisted", caller: testAdminAddr, poolPath: "gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:100", expectedError: errInvalidWhitelistedPool},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrderWithoutWhitelist(cur)
			d.store.GetWhitelistedPools().Set(shallowPool, true)
			d.store.GetWhitelistedPools().Set(deepPool, true)

			restrictWhitelist(cur, keeper.DCAManagerRole)

			if tt.grant != manager.AdminRole {
				keeper.GrantRole(cross(cur), tt.grant, testKeeperAddr)
			}

			remove := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) { d.RemoveWhitelistedPool(0, rlm, tt.poolPath) })
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, remove)
				uassert.Equal(t, 2, d.store.GetWhitelistedPools().Size())
			} else {
				remove()
				uassert.False(t, d.IsWhitelistedPool(tt.poolPath))
				uassert.True(t, d.IsWhitelistedPool(deepPool), "other pools stay whitelisted")
			}

			resetWhitelistWiring(cur)
		})
	}
}

func TestWhitelistCallsRejectedWhileExecuting(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")

	tests := []struct {
		name string
		call func(d *dcaOrderImpl, rlm realm)
	}{
		{name: "add pool", call: func(d *dcaOrderImpl, rlm realm) { d.AddWhitelistedPool(0, rlm, shallowPool) }},
		{name: "remove pool", call: func(d *dcaOrderImpl, rlm realm) { d.RemoveWhitelistedPool(0, rlm, shallowPool) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.SetExecuting(0, cur, true)

			// The lock is checked before the caller is authorized.
			uassert.PanicsContains(t, cur, errReentrant, func() {
				tt.call(d, cur)
			})
		})
	}
}

func TestGetWhitelistedPools(cur realm, t *testing.T) {
	d := newTestDCAOrderWithoutWhitelist(cur)
	for _, poolPath := range []string{"c", "a", "b"} {
		d.store.GetWhitelistedPools().Set(poolPath, true)
	}

	tests := []struct {
		name     string
		offset   int
		count    int
		expected string
	}{
		{name: "all in key order", offset: 0, count: 10, expected: "a,b,c"},
		{name: "first page", offset: 0, count: 2, expected: "a,b"},
		{name: "second page", offset: 2, count: 2, expected: "c"},
		{name: "past the end", offset: 3, count: 2, expected: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			poolPaths := []string{}
			d.GetWhitelistedPools().IterateByOffset(tt.offset, tt.count, func(key string, _ any) bool {
				poolPaths = append(poolPaths, key)
				return false
			})

			uassert.Equal(t, tt.expected, strings.Join(poolPaths, ","))
		})
	}
}

func TestCreateOrderRequiresWhitelistedPool(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	bazPool := ensurePool(cur, testBarPath, testBazPath, testFee500, "1000000")

	tests := []struct {
		name          string
		whitelisted   []string
		expectedError string
	}{
		{name: "no whitelisted pool", expectedError: errInvalidPool},
		{name: "only another pair is whitelisted", whitelisted: []string{bazPool}, expectedError: errInvalidPool},
		{name: "one pool of the pair is whitelisted", whitelisted: []string{shallowPool}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrderWithoutWhitelist(cur)
			for _, poolPath := range tt.whitelisted {
				d.store.GetWhitelistedPools().Set(poolPath, true)
				setTestLoosePriceLimits(d.store.GetPairPriceLimits(), poolPath)
			}

			fund(cur, testAliceAddr, 1000)

			create := func() {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) {
					d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1000, 1)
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

func TestPoolSelectionUsesWhitelistedPools(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")

	tests := []struct {
		name               string
		whitelisted        []string
		expectedPool       string
		expectedCandidates string
	}{
		{name: "both pools compete", whitelisted: []string{shallowPool, deepPool}, expectedPool: deepPool, expectedCandidates: shallowPool + "," + deepPool},
		{name: "the deep pool is skipped unless whitelisted", whitelisted: []string{shallowPool}, expectedPool: shallowPool, expectedCandidates: shallowPool},
		{name: "no whitelisted pool", expectedCandidates: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			selectedPool, candidates := selectPool(newTestWhitelist(tt.whitelisted...), testLoosePriceLimit(), 0, testFooPath, testBarPath, 10_000, true)

			poolPaths := []string{}
			for _, candidate := range candidates {
				poolPaths = append(poolPaths, candidate.poolPath)
			}

			uassert.Equal(t, tt.expectedCandidates, strings.Join(poolPaths, ","))

			if tt.expectedPool == "" {
				uassert.True(t, selectedPool == nil, "no pool must be selected")
				return
			}

			uassert.Equal(t, tt.expectedPool, selectedPool.poolPath)
		})
	}
}

func TestExecuteGroupTradesOnWhitelistedPools(cur realm, t *testing.T) {
	ensureStack(cur)
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")

	tests := []struct {
		name          string
		removed       []string // pools removed from the whitelist after the order
		expectedPool  string   // quoted pool, "" when the round reverts
		expectedError string
	}{
		{name: "the best whitelisted pool", expectedPool: deepPool},
		{name: "a removed pool is no longer used", removed: []string{deepPool}, expectedPool: shallowPool},
		{name: "a pair without whitelisted pools reverts", removed: []string{shallowPool, deepPool}, expectedError: errNoEligiblePool},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			createFundedOrder(cur, d, testAliceAddr, 1000, 2)

			for _, poolPath := range tt.removed {
				callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.RemoveWhitelistedPool(0, rlm, poolPath) })
			}

			skipToDue(d, keeperGroupID)
			uassert.Equal(t, tt.expectedPool, quoteField(d.GetExecutionQuote(keeperGroupID), "selectedPool"))

			execute := func() {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, keeperGroupID, 0, 0, 0) })
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, execute)
				uassert.Equal(t, uint64(0), mustGroup(d, keeperGroupID).Round())

				return
			}

			execute()
			markClock()
			uassert.Equal(t, uint64(1), mustGroup(d, keeperGroupID).Round())
			uassert.True(t, time.Now().Unix() < mustGroup(d, keeperGroupID).NextExecutionTimestamp(), "the next round is scheduled")
		})
	}
}
