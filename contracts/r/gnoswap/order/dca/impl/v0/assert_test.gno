package impl

import (
	"chain"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

func TestEntryPointsRejectReentry(cur realm, t *testing.T) {
	tests := []struct {
		name string
		call func(d *dcaOrderImpl, rlm realm)
	}{
		{name: "CreateOrder", call: func(d *dcaOrderImpl, rlm realm) {
			d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1000, 1)
		}},
		{name: "CancelOrder", call: func(d *dcaOrderImpl, rlm realm) { d.CancelOrder(0, rlm, 1) }},
		{name: "Claim", call: func(d *dcaOrderImpl, rlm realm) { d.Claim(0, rlm, 1) }},
		{name: "ExecuteGroup", call: func(d *dcaOrderImpl, rlm realm) { d.ExecuteGroup(0, rlm, testGroupID, 0, 0) }},
		{name: "ClaimGroupOrders", call: func(d *dcaOrderImpl, rlm realm) { d.ClaimGroupOrders(0, rlm, testGroupID, 0, 10) }},
		{name: "SetExecutionFeeRate", call: func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, 10) }},
		{name: "SetSlotStep", call: func(d *dcaOrderImpl, rlm realm) { d.SetSlotStep(0, rlm, intervalDay, intervalHour) }},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.SetExecuting(0, cur, true)

			uassert.AbortsContains(t, cur, errReentrant, func() {
				callAs(cur, testAdminAddr, func(_ int, rlm realm) { tt.call(d, rlm) })
			})
		})
	}
}

func TestAssertIsNotExecuting(cur realm, t *testing.T) {
	tests := []struct {
		name        string
		executing   bool
		expectPanic bool
	}{
		{name: "idle", executing: false, expectPanic: false},
		{name: "inside a swap", executing: true, expectPanic: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.SetExecuting(0, cur, tt.executing)

			if tt.expectPanic {
				uassert.PanicsContains(t, cur, errReentrant, func() { d.assertIsNotExecuting() })
				return
			}

			uassert.NotPanics(t, cur, func() { d.assertIsNotExecuting() })
		})
	}
}

func TestAssertIsValidPair(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		inputToken    string
		outputToken   string
		expectedPanic string
	}{
		{name: "pair with a pool", inputToken: testFooPath, outputToken: testBarPath},
		{name: "reverse direction uses the same pool", inputToken: testBarPath, outputToken: testFooPath},
		{name: "same token", inputToken: testFooPath, outputToken: testFooPath, expectedPanic: errInvalidToken},
		{name: "single-pool pair", inputToken: testBazPath, outputToken: testBarPath},
		{name: "pair without a pool", inputToken: testFooPath, outputToken: testBazPath, expectedPanic: errInvalidPool},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			call := func() { assertIsValidPair(tt.inputToken, tt.outputToken) }
			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, call)
				return
			}

			uassert.NotPanics(t, cur, call)
		})
	}
}

func TestAssertIsAllowedInterval(cur realm, t *testing.T) {
	tests := []struct {
		name        string
		interval    int64
		expectPanic bool
	}{
		{name: "minute", interval: intervalMinute},
		{name: "month", interval: intervalMonth},
		{name: "not in the list", interval: 120, expectPanic: true},
		{name: "zero", interval: 0, expectPanic: true},
		{name: "negative", interval: -intervalMinute, expectPanic: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			config := getTestConfig(cur)
			call := func() { assertIsAllowedInterval(config, tt.interval) }

			if tt.expectPanic {
				uassert.PanicsContains(t, cur, errInvalidInterval, call)
				return
			}

			uassert.NotPanics(t, cur, call)
		})
	}
}

func TestAssertIsAllowedSlot(cur realm, t *testing.T) {
	tests := []struct {
		name        string
		interval    int64
		slotOffset  int64
		expectPanic bool
	}{
		{name: "minute slot 0", interval: intervalMinute, slotOffset: 0},
		{name: "daily hour", interval: intervalDay, slotOffset: 9 * intervalHour},
		{name: "daily last hour", interval: intervalDay, slotOffset: 23 * intervalHour},
		{name: "weekly monday", interval: intervalWeek, slotOffset: 4 * intervalDay},
		{name: "monthly last day", interval: intervalMonth, slotOffset: 29 * intervalDay},
		{name: "minute with an offset", interval: intervalMinute, slotOffset: 30, expectPanic: true},
		{name: "daily half hour", interval: intervalDay, slotOffset: 9*intervalHour + 30*intervalMinute, expectPanic: true},
		{name: "full interval", interval: intervalDay, slotOffset: intervalDay, expectPanic: true},
		{name: "negative", interval: intervalDay, slotOffset: -intervalHour, expectPanic: true},
		{name: "interval not allowed", interval: 120, slotOffset: 0, expectPanic: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			config := getTestConfig(cur)
			call := func() { assertIsAllowedSlot(config, tt.interval, tt.slotOffset) }

			if tt.expectPanic {
				uassert.PanicsContains(t, cur, errInvalidSlotOffset, call)
				return
			}

			uassert.NotPanics(t, cur, call)
		})
	}
}

func TestAssertIsValidOrderSize(cur realm, t *testing.T) {
	tests := []struct {
		name               string
		amountPerExecution int64
		executionCount     int64
		expectedPanic      string
	}{
		{name: "minimum order", amountPerExecution: defaultMinAmountPerExecution, executionCount: 1},
		{name: "maximum rounds", amountPerExecution: 1000, executionCount: defaultMaxExecutionCount},
		{name: "max int64 amount passes the size check", amountPerExecution: 9_223_372_036_854_775_807, executionCount: 1},
		{name: "zero amount", amountPerExecution: 0, executionCount: 1, expectedPanic: errInvalidAmount},
		{name: "negative amount", amountPerExecution: -1, executionCount: 1, expectedPanic: errInvalidAmount},
		{name: "zero rounds", amountPerExecution: 1000, executionCount: 0, expectedPanic: errInvalidExecutionCount},
		{name: "negative rounds", amountPerExecution: 1000, executionCount: -1, expectedPanic: errInvalidExecutionCount},
		{name: "too many rounds", amountPerExecution: 1000, executionCount: defaultMaxExecutionCount + 1, expectedPanic: errInvalidExecutionCount},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			config := getTestConfig(cur)
			call := func() { assertIsValidOrderSize(config, tt.amountPerExecution, tt.executionCount) }

			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, call)
				return
			}

			uassert.NotPanics(t, cur, call)
		})
	}
}

func TestAssertIsOrderOwner(cur realm, t *testing.T) {
	group := newTestGroup()

	order, err := pdca.NewOrder(1, testAliceAddr, group, 100, 1, 1_000, 1)
	if err != nil {
		panic(err)
	}

	tests := []struct {
		name        string
		caller      address
		expectPanic bool
	}{
		{name: "owner", caller: testAliceAddr},
		{name: "another address", caller: testMalloryAddr, expectPanic: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			call := func() { assertIsOrderOwner(order, tt.caller) }
			if tt.expectPanic {
				uassert.PanicsContains(t, cur, errNotOrderOwner, call)
				return
			}

			uassert.NotPanics(t, cur, call)
		})
	}
}

func TestAssertIsAdminCall(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		spoofRealm    bool
		sendCoins     bool
		executing     bool
		expectedError string
	}{
		{name: "admin", caller: testAdminAddr},
		{name: "spoofed realm", caller: testAdminAddr, spoofRealm: true, expectedError: "rlm does not match the current crossing frame"},
		{name: "native coin sent", caller: testAdminAddr, sendCoins: true, expectedError: "handle native coin is not allowed"},
		{name: "group execution in progress", caller: testAdminAddr, executing: true, expectedError: errReentrant},
		{name: "not admin or governance", caller: testAliceAddr, expectedError: "unauthorized"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.SetExecuting(0, cur, tt.executing)

			if tt.sendCoins {
				testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
				defer testing.SetOriginSend(chain.Coins{})
			}

			var prevAddr address

			call := func() {
				callAs(cur, tt.caller, func(_ int, rlm realm) {
					if tt.spoofRealm {
						rlm = cur
					}

					prevAddr = d.assertIsAdminCall(0, rlm).Address()
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, call)
				return
			}

			call()
			uassert.Equal(t, tt.caller, prevAddr)
		})
	}
}
