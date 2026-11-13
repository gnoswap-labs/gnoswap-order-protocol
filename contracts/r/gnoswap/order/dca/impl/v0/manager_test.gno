package impl

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/order/access/manager/v0"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/onbloc/foo"
)

// restrictManagerSettings assigns the manager setting selectors on the proxy
// path to PoolManagerRole, as the keeper realm does at deployment.
func restrictManagerSettings(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRoles(
		cross(cur),
		testEscrowPath,
		[]manager.Selector{keeper.SelectorSetTokenMinAmountPerExecution, keeper.SelectorSetPairPriceLimit},
		keeper.PoolManagerRole,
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
		{name: "pool manager sets a minimum", caller: testKeeperAddr, grant: keeper.PoolManagerRole, tokenPath: testFooPath, amount: 5_000, expected: 5_000},
		{name: "pool manager updates a minimum", caller: testKeeperAddr, grant: keeper.PoolManagerRole, before: 1_000, tokenPath: testFooPath, amount: 5_000, expected: 5_000},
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

func TestSetPairPriceLimit(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		caller        address
		grant         manager.RoleId
		before        string // limit before the call, "" for none
		inputToken    string
		outputToken   string
		value         string
		expected      string // "" when no limit is left
		expectedError string
	}{
		{name: "admin sets a limit", caller: testAdminAddr, inputToken: testFooPath, outputToken: testBarPath, value: "1000", expected: "1000"},
		{name: "pool manager sets a limit", caller: testKeeperAddr, grant: keeper.PoolManagerRole, inputToken: testFooPath, outputToken: testBarPath, value: "1000", expected: "1000"},
		{name: "pool manager updates a limit", caller: testKeeperAddr, grant: keeper.PoolManagerRole, before: "500", inputToken: testFooPath, outputToken: testBarPath, value: "1000", expected: "1000"},
		{name: "zero removes the limit", caller: testAdminAddr, before: "500", inputToken: testFooPath, outputToken: testBarPath, value: "0"},
		{name: "dca keeper is rejected", caller: testKeeperAddr, grant: keeper.DCAKeeperRole, inputToken: testFooPath, outputToken: testBarPath, value: "1000", expectedError: errNotKeeper},
		{name: "non-manager is rejected", caller: testMalloryAddr, inputToken: testFooPath, outputToken: testBarPath, value: "1000", expectedError: errNotKeeper},
		{name: "same token", caller: testAdminAddr, inputToken: testFooPath, outputToken: testFooPath, value: "1000", expectedError: errInvalidToken},
		{name: "malformed value", caller: testAdminAddr, inputToken: testFooPath, outputToken: testBarPath, value: "-1", expectedError: errInvalidPriceLimit},
		{name: "empty value", caller: testAdminAddr, inputToken: testFooPath, outputToken: testBarPath, value: "", expectedError: errInvalidPriceLimit},
		{name: "unregistered token", caller: testAdminAddr, inputToken: testFooPath, outputToken: "gno.land/r/unknown/token", value: "1000", expectedError: errInvalidToken},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrderWithoutWhitelist(cur)
			if tt.before != "" {
				d.store.GetPairPriceLimits().Set(pdca.PairKey(tt.inputToken, tt.outputToken), pdca.NewPairPriceLimit(u256.MustFromDecimal(tt.before), 1))
			}

			restrictManagerSettings(cur)
			grantTestKeeper(cur, tt.grant)

			set := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) {
					d.SetPairPriceLimit(0, rlm, tt.inputToken, tt.outputToken, tt.value)
				})
			}

			expected := tt.expected
			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, set)
				expected = tt.before
			} else {
				set()
			}

			limit, found := d.GetPairPriceLimit(tt.inputToken, tt.outputToken)
			uassert.Equal(t, expected != "", found)

			if found {
				uassert.Equal(t, expected, limit.MinOutputPerInputX128().ToString())
			}

			// The reverse direction is a separate limit.
			_, reverseFound := d.GetPairPriceLimit(tt.outputToken, tt.inputToken)
			uassert.False(t, reverseFound, "a limit is set per direction")

			resetWhitelistWiring(cur)
		})
	}
}

func TestPairWithoutPriceLimitCannotTrade(cur realm, t *testing.T) {
	ensureStack(cur)
	ensurePublicRounds(cur)

	d := newTestDCAOrder(cur)
	createFundedOrder(cur, d, testAliceAddr, 1_000, 2)

	// Removing the limit stops new orders and rounds of the pair direction.
	d.store.GetPairPriceLimits().Remove(pdca.PairKey(testFooPath, testBarPath))

	fund(cur, testBobAddr, 1_000)
	uassert.AbortsContains(t, cur, errMissingPriceLimit, func() {
		callAs(cur, testBobAddr, func(_ int, rlm realm) {
			d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1_000, 1)
		})
	})

	skipToDue(d, testGroupID)
	uassert.AbortsContains(t, cur, reasonNoPriceLimit, func() {
		callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
			d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
		})
	})
	markClock()

	quote := d.GetExecutionQuote(testGroupID)
	uassert.Equal(t, int64(0), quoteInt(quote, "expectedAmountOut"))
	uassert.Equal(t, "0", quoteField(quote, "minOutputPerInputX128"))
	uassert.Equal(t, codeNoPriceLimit, quoteField(quote, "ineligibleCode"))

	// Owners can still leave.
	refundedAmount := int64(0)

	callAs(cur, testAliceAddr, func(_ int, rlm realm) {
		refundedAmount, _ = d.CancelOrder(0, rlm, 1)
	})
	uassert.Equal(t, int64(2_000), refundedAmount)
}

func TestExecuteGroupSellsWithinThePriceLimit(cur realm, t *testing.T) {
	ensureStack(cur)
	ensurePublicRounds(cur)

	d := newTestDCAOrder(cur)
	deepPool := ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	shallowPool := ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")

	createFundedOrder(cur, d, testAliceAddr, 10_000, 2)
	skipToDue(d, testGroupID)

	// A limit 2% under the deep pool's rate.
	limit := testPriceLimitFromPool(deepPool, testFooPath, testBarPath, 200)
	getPairPriceLimit(d.store.GetPairPriceLimits(), testFooPath, testBarPath).Update(limit.MinOutputPerInputX128(), time.Now().Unix())

	quote := d.GetExecutionQuote(testGroupID)
	uassert.Equal(t, limit.MinOutputPerInputX128().ToString(), quoteField(quote, "minOutputPerInputX128"))
	uassert.Equal(t, deepPool, quoteField(quote, "selectedPool"))
	uassert.True(t, deepPool != shallowPool, "two pools are quoted")

	executedAmountIn, executedAmountOut := int64(0), int64(0)

	callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
		// No keeper floor: the price limit alone bounds the round.
		executedAmountIn, executedAmountOut = d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
	})
	markClock()

	uassert.Equal(t, int64(10_000), executedAmountIn)

	limitAmountOut := u256.MulDiv(u256.NewUint(10_000), limit.MinOutputPerInputX128(), u256.One().Lsh(u256.One(), 128)).Int64()
	executionFeeAmount, err := pdca.CalculateExecutionFeeAmount(limitAmountOut, d.store.GetConfig().ExecutionFeeRate())
	uassert.NoError(t, err)
	uassert.True(t, executedAmountOut >= limitAmountOut-executionFeeAmount-1, "the round output reaches the price limit")
}

func TestStalePairPriceLimitStopsRounds(cur realm, t *testing.T) {
	ensureStack(cur)
	ensurePublicRounds(cur)

	d := newTestDCAOrder(cur)
	d.store.GetConfig().SetMaxPairPriceLimitAge(minMaxPairPriceLimitAge)

	createFundedOrder(cur, d, testAliceAddr, 1_000, 2)
	skipToDue(d, testGroupID)

	limit := getPairPriceLimit(d.store.GetPairPriceLimits(), testFooPath, testBarPath)
	limit.Update(limit.MinOutputPerInputX128(), time.Now().Unix()-minMaxPairPriceLimitAge-1)

	// A limit older than its maximum age leaves no pool eligible.
	uassert.AbortsContains(t, cur, reasonPriceLimitStale, func() {
		callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
			d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
		})
	})

	quote := d.GetExecutionQuote(testGroupID)
	uassert.Equal(t, int64(0), quoteInt(quote, "expectedAmountOut"))
	uassert.Equal(t, codePriceLimitStale, quoteField(quote, "ineligibleCode"))

	// Refreshing the limit resumes the rounds.
	limit.Update(limit.MinOutputPerInputX128(), time.Now().Unix())

	executedAmountIn := int64(0)

	callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
		executedAmountIn, _ = d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
	})
	markClock()

	uassert.Equal(t, int64(1_000), executedAmountIn)
}

func TestForceCancelOrder(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		caller        address
		grant         manager.RoleId
		expectedError string
	}{
		{name: "dca keeper force-cancels an order", caller: testKeeperAddr, grant: keeper.DCAKeeperRole},
		{name: "pool manager is rejected", caller: testKeeperAddr, grant: keeper.PoolManagerRole, expectedError: errNotKeeper},
		{name: "owner is rejected", caller: testAliceAddr, expectedError: errNotKeeper},
		{name: "admin is rejected", caller: testAdminAddr, expectedError: errNotKeeper},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 3)

			testing.SetRealm(testing.NewUserRealm(testAdminAddr))
			keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorForceCancelOrder, keeper.DCAKeeperRole)
			grantTestKeeper(cur, tt.grant)

			ownerInputBefore := foo.BalanceOf(testAliceAddr)
			callerInputBefore := foo.BalanceOf(tt.caller)

			refundedAmount, claimedAmount := int64(0), int64(0)
			forceCancel := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) {
					refundedAmount, claimedAmount = d.ForceCancelOrder(0, rlm, orderID)
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, forceCancel)
				uassert.True(t, d.ExistsOrder(orderID), "the order stays")
			} else {
				forceCancel()
				uassert.Equal(t, int64(3_000), refundedAmount)
				uassert.Equal(t, int64(0), claimedAmount)
				uassert.False(t, d.ExistsOrder(orderID), "the order is closed")
				// The refund goes to the owner, not to the keeper.
				uassert.Equal(t, int64(3_000), foo.BalanceOf(testAliceAddr)-ownerInputBefore)
				uassert.Equal(t, int64(0), foo.BalanceOf(tt.caller)-callerInputBefore)
			}

			resetWhitelistWiring(cur)
		})
	}
}
