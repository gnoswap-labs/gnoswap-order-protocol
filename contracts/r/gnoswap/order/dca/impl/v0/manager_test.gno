package impl

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/order/access/manager/v0"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/pool"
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
			// Raising the token minimum makes the order eligible.
			d.store.GetTokenMinAmountsPerExecution().Set(testFooPath, int64(2_000))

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

// forceCancelReasonOf returns forceCancelReason of an order now.
func forceCancelReasonOf(d *dcaOrderImpl, orderID uint64) (string, error) {
	order, group, err := d.getOrderWithGroup(orderID)
	if err != nil {
		panic(err.Error())
	}

	return d.forceCancelReason(order, group, time.Now().Unix())
}

func TestForceCancelReason(cur realm, t *testing.T) {
	ensureStack(cur)
	ensurePublicRounds(cur)

	deepPool := pool.GetPoolPath(testBarPath, testFooPath, testFee3000)

	// tightenLimit sets the FOO>BAR limit 2% under the deep pool's rate,
	// so a round fills only what the pools hold within 2% of their price.
	tightenLimit := func(d *dcaOrderImpl) {
		limit := testPriceLimitFromPool(deepPool, testFooPath, testBarPath, 200)
		getPairPriceLimit(d.store.GetPairPriceLimits(), testFooPath, testBarPath).Update(limit.MinOutputPerInputX128(), time.Now().Unix())
	}

	tests := []struct {
		name     string
		setup    func(d *dcaOrderImpl) uint64 // returns the order to check
		expected string                       // reason; "" when not blocking
		detail   string                       // part of the rejection, when checked
	}{
		{
			name: "healthy order before its round is due",
			setup: func(d *dcaOrderImpl) uint64 {
				return createFundedOrder(cur, d, testAliceAddr, 1_000, 3)
			},
		},
		{
			name: "healthy order in a due round",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 3)
				skipToDue(d, testGroupID)

				return orderID
			},
		},
		{
			name: "order below the current token minimum",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 3)
				d.store.GetTokenMinAmountsPerExecution().Set(testFooPath, int64(1_001))

				return orderID
			},
			expected: forceCancelBelowMinAmount,
		},
		{
			name: "order at the current token minimum",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 3)
				d.store.GetTokenMinAmountsPerExecution().Set(testFooPath, int64(1_000))

				return orderID
			},
		},
		{
			name: "dust order credited no output in a due round",
			setup: func(d *dcaOrderImpl) uint64 {
				createFundedOrder(cur, d, testAliceAddr, 10_000, 3)
				orderID := createFundedOrder(cur, d, testBobAddr, 1, 3)
				skipToDue(d, testGroupID)

				return orderID
			},
			expected: forceCancelNoOrderOutput,
		},
		{
			name: "dust order before its round is due",
			setup: func(d *dcaOrderImpl) uint64 {
				createFundedOrder(cur, d, testAliceAddr, 10_000, 3)
				return createFundedOrder(cur, d, testBobAddr, 1, 3)
			},
		},
		{
			name: "order too large for the pools within the limit",
			setup: func(d *dcaOrderImpl) uint64 {
				createFundedOrder(cur, d, testAliceAddr, 1_000, 1)
				orderID := createFundedOrder(cur, d, testBobAddr, 10_000_000, 1)
				tightenLimit(d)
				skipToDue(d, testGroupID)

				return orderID
			},
			expected: forceCancelExceedsPoolCapacity,
		},
		{
			name: "small order in a round blocked by a larger one",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 1)
				createFundedOrder(cur, d, testBobAddr, 10_000_000, 1)
				tightenLimit(d)
				skipToDue(d, testGroupID)

				return orderID
			},
			detail: "a larger order sells",
		},
		{
			name: "only order of a round too large for the pools",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testBobAddr, 10_000_000, 1)
				tightenLimit(d)
				skipToDue(d, testGroupID)

				return orderID
			},
			expected: forceCancelExceedsPoolCapacity,
		},
		{
			// 2 x 150000 exceeds the ~192000 the pools fill within the limit,
			// and so does each order's round without the other.
			name: "one of equal largest orders of an over-capacity round",
			setup: func(d *dcaOrderImpl) uint64 {
				createFundedOrder(cur, d, testAliceAddr, 150_000, 1)
				orderID := createFundedOrder(cur, d, testBobAddr, 150_000, 1)
				tightenLimit(d)
				skipToDue(d, testGroupID)

				return orderID
			},
			expected: forceCancelExceedsPoolCapacity,
		},
		{
			name: "large order when every pool is past the price limit",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testBobAddr, 10_000_000, 1)
				// 5% above the pool rate: no pool sells a unit at the limit.
				limit := testPriceLimitFromPool(deepPool, testFooPath, testBarPath, -500)
				getPairPriceLimit(d.store.GetPairPriceLimits(), testFooPath, testBarPath).Update(limit.MinOutputPerInputX128(), time.Now().Unix())
				skipToDue(d, testGroupID)

				return orderID
			},
			detail: "fills part of the round",
		},
		{
			name: "every order when the pair has no price limit",
			setup: func(d *dcaOrderImpl) uint64 {
				createFundedOrder(cur, d, testAliceAddr, 1_000, 3)
				orderID := createFundedOrder(cur, d, testBobAddr, 1_000, 3)
				d.store.GetPairPriceLimits().Remove(pdca.PairKey(testFooPath, testBarPath))
				skipToDue(d, testGroupID)

				return orderID
			},
		},
		{
			name: "large order when the price limit is stale",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testBobAddr, 10_000_000, 1)
				d.store.GetConfig().SetMaxPairPriceLimitAge(minMaxPairPriceLimitAge)

				limit := testPriceLimitFromPool(deepPool, testFooPath, testBarPath, 200)
				getPairPriceLimit(d.store.GetPairPriceLimits(), testFooPath, testBarPath).Update(
					limit.MinOutputPerInputX128(), time.Now().Unix()-minMaxPairPriceLimitAge-1,
				)
				skipToDue(d, testGroupID)

				return orderID
			},
			detail: "fills part of the round",
		},
		{
			name: "order whose rounds all executed",
			setup: func(d *dcaOrderImpl) uint64 {
				orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 1)
				d.store.GetTokenMinAmountsPerExecution().Set(testFooPath, int64(2_000))
				executeDue(cur, d, testGroupID)

				return orderID
			},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := tt.setup(d)

			reason, err := forceCancelReasonOf(d, orderID)
			if tt.expected == "" {
				uassert.ErrorContains(t, err, errOrderNotBlocking)
				uassert.ErrorContains(t, err, tt.detail)
				uassert.Equal(t, "", reason)

				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expected, reason)
		})
	}
}

func TestForceCancelOrderRejectsAHealthyOrder(cur realm, t *testing.T) {
	ensureStack(cur)

	d := newTestDCAOrder(cur)
	orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 3)

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorForceCancelOrder, keeper.DCAKeeperRole)
	grantTestKeeper(cur, keeper.DCAKeeperRole)

	defer resetWhitelistWiring(cur)

	ownerInputBefore := foo.BalanceOf(testAliceAddr)

	uassert.AbortsContains(t, cur, errOrderNotBlocking, func() {
		callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
			d.ForceCancelOrder(0, rlm, orderID)
		})
	})

	uassert.True(t, d.ExistsOrder(orderID), "the order stays")
	uassert.Equal(t, ownerInputBefore, foo.BalanceOf(testAliceAddr))

	logs, err := d.GetOrderExecutionLogs(orderID, 10)
	uassert.NoError(t, err)
	uassert.Equal(t, 1, len(logs), "its execution log stays")
}

// TestForceCancelOrderShrinksAnOverCapacityRoundOrderByOrder: the pools fill
// about 192000 within the limit, so a round of three 100000 orders fills only
// once two are gone. Each is the round's largest in turn, so the keeper
// cancels them one after the other, until the round fills and the last
// order is healthy again.
func TestForceCancelOrderShrinksAnOverCapacityRoundOrderByOrder(cur realm, t *testing.T) {
	ensureStack(cur)
	ensurePublicRounds(cur)

	d := newTestDCAOrder(cur)
	deepPool := pool.GetPoolPath(testBarPath, testFooPath, testFee3000)

	orderIDs := []uint64{
		createFundedOrder(cur, d, testAliceAddr, 100_000, 1),
		createFundedOrder(cur, d, testBobAddr, 100_000, 1),
		createFundedOrder(cur, d, testAliceAddr, 100_000, 1),
	}

	limit := testPriceLimitFromPool(deepPool, testFooPath, testBarPath, 200)
	getPairPriceLimit(d.store.GetPairPriceLimits(), testFooPath, testBarPath).Update(limit.MinOutputPerInputX128(), time.Now().Unix())
	skipToDue(d, testGroupID)

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorForceCancelOrder, keeper.DCAKeeperRole)
	grantTestKeeper(cur, keeper.DCAKeeperRole)

	defer resetWhitelistWiring(cur)

	forceCancel := func(orderID uint64) {
		callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
			d.ForceCancelOrder(0, rlm, orderID)
		})
	}

	// 300000, then 200000: neither fills, and every order is the largest.
	for _, orderID := range orderIDs[:2] {
		reason, err := forceCancelReasonOf(d, orderID)
		uassert.NoError(t, err)
		uassert.Equal(t, forceCancelExceedsPoolCapacity, reason)

		forceCancel(orderID)
		uassert.False(t, d.ExistsOrder(orderID), "the order is closed")
	}

	// 100000 fills: the last order blocks nothing.
	uassert.AbortsContains(t, cur, errOrderNotBlocking, func() { forceCancel(orderIDs[2]) })

	executedAmountIn := int64(0)

	callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
		executedAmountIn, _ = d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
	})
	markClock()

	uassert.Equal(t, int64(100_000), executedAmountIn)
}

// TestForceCancelOrderRejectsAnOrderOfAnEmptyPool: a pool without liquidity
// quotes a partial fill of nothing, so no smaller round fills and the
// order stays, whatever its size.
func TestForceCancelOrderRejectsAnOrderOfAnEmptyPool(cur realm, t *testing.T) {
	ensureStack(cur)
	ensurePublicRounds(cur)

	emptyPool := ensureEmptyPool(cur, testBarPath, testFooPath, testFee10000)

	d := newTestDCAOrderWithoutWhitelist(cur)
	setTestWhitelist(cur, emptyPool)

	defer resetWhitelistWiring(cur)

	// A valid limit 2% below the empty pool's tick-0 rate.
	limit := testPriceLimitFromPool(emptyPool, testFooPath, testBarPath, 200)
	d.store.GetPairPriceLimits().Set(pdca.PairKey(testFooPath, testBarPath), pdca.NewPairPriceLimit(limit.MinOutputPerInputX128(), time.Now().Unix()))

	orderID := createFundedOrder(cur, d, testAliceAddr, 1_000, 3)
	skipToDue(d, testGroupID)

	reason, err := forceCancelReasonOf(d, orderID)
	uassert.ErrorContains(t, err, errOrderNotBlocking)
	uassert.ErrorContains(t, err, "fills part of the round")
	uassert.Equal(t, "", reason)

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorForceCancelOrder, keeper.DCAKeeperRole)
	grantTestKeeper(cur, keeper.DCAKeeperRole)

	uassert.AbortsContains(t, cur, errOrderNotBlocking, func() {
		callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
			d.ForceCancelOrder(0, rlm, orderID)
		})
	})
	uassert.True(t, d.ExistsOrder(orderID), "the order stays")
}
