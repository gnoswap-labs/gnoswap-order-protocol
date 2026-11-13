package impl

import (
	"strings"
	"testing"
	"time"

	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/order/whitelist"
)

// resetWhitelistWiring clears shared whitelist entries and test memberships.
func resetWhitelistWiring(cur realm) {
	clearTestWhitelist(cur)
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, testKeeperAddr)
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, testKeeperAddr)
	keeper.RevokeRole(cross(cur), keeper.PoolManagerRole, testKeeperAddr)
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
			setTestWhitelist(cur, tt.whitelisted...)

			for _, poolPath := range tt.whitelisted {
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
			selectedPool, candidates := selectPool(newTestWhitelist(tt.whitelisted...), testLoosePriceLimit(), 0, defaultMaxPairPriceLimitAge, testFooPath, testBarPath, 10_000, true)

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
				testing.SetRealm(testing.NewUserRealm(testAdminAddr))
				whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetDCA, poolPath)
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
