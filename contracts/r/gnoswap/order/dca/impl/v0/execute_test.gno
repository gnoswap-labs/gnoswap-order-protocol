package impl

import (
	"strconv"
	"strings"
	"testing"
	"time"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/utils/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/whitelist"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const testMaxUint256 = "115792089237316195423570985008687907853269984665640564039457584007913129639935"

// seedGroup stores a scheduled group of a pair without any order,
// due at nextExecutionTimestamp. No funds back its order amount.
func seedGroup(d *dcaOrderImpl, inputToken string, outputToken string, orderAmount int64, nextExecutionTimestamp int64) string {
	groupID := pdca.MakeGroupID(inputToken, outputToken, intervalMinute, 0)
	group := pdca.NewGroup(groupID, inputToken, outputToken, intervalMinute, 0, nextExecutionTimestamp)
	d.store.GetGroups().Set(groupID, group)

	if err := d.rescheduleGroup(group, orderAmount, nextExecutionTimestamp); err != nil {
		panic(err.Error())
	}

	return groupID
}

// indexOrderAmount indexes an order of amountPerExecution at executionFeeRate
// in a seeded group, selling in every round; it does nothing for amount 0.
func indexOrderAmount(d *dcaOrderImpl, groupID string, executionFeeRate int64, amountPerExecution int64) {
	if amountPerExecution <= 0 {
		return
	}

	d.store.GetOrderAmountsByGroup().Set(pdca.GroupOrderAmountKey(groupID, executionFeeRate, amountPerExecution, 1), ^uint64(0))
}

// quoteField reads a string field of GetExecutionQuote's JSON.
func quoteField(quote string, key string) string {
	marker := `"` + key + `":"`

	start := strings.Index(quote, marker)
	if start < 0 {
		return ""
	}

	start += len(marker)

	return quote[start : start+strings.Index(quote[start:], `"`)]
}

func quoteInt(quote string, key string) int64 {
	value, err := strconv.ParseInt(quoteField(quote, key), 10, 64)
	if err != nil {
		panic(err.Error())
	}

	return value
}

func TestExecuteGroupRejects(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name              string
		setup             func(cur realm, d *dcaOrderImpl) string // returns the group ID
		expectedAmountIn  int64
		amountOutMin      int64
		minOrderAmountOut int64
		expectedError     string
	}{
		{
			name:              "negative minOrderAmountOut",
			setup:             func(_ realm, _ *dcaOrderImpl) string { return testGroupID },
			minOrderAmountOut: -1,
			expectedError:     errInvalidAmount,
		},
		{
			name:          "negative amountOutMin",
			setup:         func(_ realm, _ *dcaOrderImpl) string { return testGroupID },
			amountOutMin:  -1,
			expectedError: errInvalidAmount,
		},
		{
			name:             "negative expectedAmountIn",
			setup:            func(_ realm, _ *dcaOrderImpl) string { return testGroupID },
			expectedAmountIn: -1,
			expectedError:    errInvalidAmount,
		},
		{
			name:          "missing group",
			setup:         func(_ realm, _ *dcaOrderImpl) string { return "missing" },
			expectedError: errGroupNotFound,
		},
		{
			name: "idle group",
			setup: func(_ realm, d *dcaOrderImpl) string {
				return seedGroup(d, testFooPath, testBarPath, 0, time.Now().Unix())
			},
			expectedError: errGroupNotExecutable,
		},
		{
			name: "not due yet",
			setup: func(_ realm, d *dcaOrderImpl) string {
				return seedGroup(d, testFooPath, testBarPath, 1000, time.Now().Unix()+1)
			},
			expectedError: errGroupNotExecutable,
		},
		{
			name: "pair without a pool",
			setup: func(_ realm, d *dcaOrderImpl) string {
				return seedGroup(d, testFooPath, testBazPath, 1000, time.Now().Unix())
			},
			expectedError: errNoEligiblePool,
		},
		{
			name: "no pool can fill the round",
			setup: func(_ realm, d *dcaOrderImpl) string {
				return seedGroup(d, testFooPath, testBarPath, 10_000_000_000_000, time.Now().Unix())
			},
			expectedError: "quote consumed",
		},
		{
			name: "group without an interval",
			setup: func(_ realm, d *dcaOrderImpl) string {
				groupID := pdca.MakeGroupID(testFooPath, testBarPath, 0, 0)
				group := pdca.NewGroup(groupID, testFooPath, testBarPath, 0, 0, time.Now().Unix())
				d.store.GetGroups().Set(groupID, group)
				d.rescheduleGroup(group, 1000, time.Now().Unix())

				return groupID
			},
			expectedError: "invalid input",
		},
		{
			name: "ended amount above the group amount",
			setup: func(_ realm, d *dcaOrderImpl) string {
				groupID := seedGroup(d, testFooPath, testBarPath, 1000, time.Now().Unix())
				mustGroup(d, groupID).GetOrCreateRoundMark(1).SetOrderAmount(2000)

				return groupID
			},
			expectedError: "negative order amount",
		},
		{
			name: "output below the minimum",
			setup: func(cur realm, d *dcaOrderImpl) string {
				createFundedOrder(cur, d, testAliceAddr, 1000, 1)
				skipToDue(d, testGroupID)

				return testGroupID
			},
			expectedAmountIn: 1000,
			amountOutMin:     1_000_000,
			expectedError:    errInsufficientSwapOutput,
		},
		{
			name: "group without an indexed order",
			setup: func(_ realm, d *dcaOrderImpl) string {
				return seedGroup(d, testFooPath, testBarPath, 1000, time.Now().Unix())
			},
			expectedError: "no indexed order",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			groupID := tt.setup(cur, d)

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
					d.ExecuteGroup(0, rlm, groupID, tt.expectedAmountIn, tt.amountOutMin, tt.minOrderAmountOut)
				})
			})
			markClock()
		})
	}
}

func TestExecuteGroup(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name               string
		executionCounts    []int64 // orders of 1000 each
		executedRounds     int     // rounds run before the measured one
		lateSlots          int64   // whole slots the keeper is late
		expectedAmountIn   int64
		expectedNextAmount int64
		expectEndMark      bool
	}{
		{name: "first round", executionCounts: []int64{3}, expectedAmountIn: 1000, expectedNextAmount: 1000},
		{name: "two orders sell together", executionCounts: []int64{3, 2}, expectedAmountIn: 2000, expectedNextAmount: 2000},
		{name: "an order's last round leaves the next round", executionCounts: []int64{1, 3}, expectedAmountIn: 2000, expectedNextAmount: 1000, expectEndMark: true},
		{name: "the last order's last round idles the group", executionCounts: []int64{2}, executedRounds: 1, expectedAmountIn: 1000, expectedNextAmount: 0, expectEndMark: true},
		{name: "late keeper skips missed slots", executionCounts: []int64{3}, lateSlots: 3, expectedAmountIn: 1000, expectedNextAmount: 1000},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			endRound := uint64(0)

			for _, executionCount := range tt.executionCounts {
				orderID := createFundedOrder(cur, d, testAliceAddr, 1000, executionCount)
				if endRound == 0 {
					endRound = mustOrder(d, orderID).EndRound()
				}
			}

			for i := 0; i < tt.executedRounds; i++ {
				executeDue(cur, d, testGroupID)
			}

			skipToDue(d, testGroupID)
			testing.SkipHeights(tt.lateSlots * intervalMinute / 5)

			group := mustGroup(d, testGroupID)
			scheduled := group.NextExecutionTimestamp()
			roundBefore := group.Round()
			accBefore := group.AccumulatedOutputPerAmountX128()
			fooBefore, barBefore := foo.BalanceOf(testEscrowAddr), bar.BalanceOf(testEscrowAddr)

			executedAmountIn, executedAmountOut := int64(0), int64(0)

			callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
				executedAmountIn, executedAmountOut = d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
			})
			markClock()

			group = mustGroup(d, testGroupID)
			outputPerAmount, _ := pdca.CalculateOutputPerAmountX128(executedAmountOut, executedAmountIn)

			uassert.Equal(t, tt.expectedAmountIn, executedAmountIn)
			uassert.True(t, executedAmountOut > 0, "the round must buy output")
			uassert.Equal(t, roundBefore+1, group.Round())
			uassert.Equal(t, tt.expectedNextAmount, group.OrderAmount())
			uassert.Equal(t, scheduled+(tt.lateSlots+1)*intervalMinute, group.NextExecutionTimestamp())
			uassert.True(t, group.NextExecutionTimestamp() > time.Now().Unix(), "the next slot is in the future")
			uassert.Equal(t, u256.Zero().Add(accBefore, outputPerAmount).ToString(), group.AccumulatedOutputPerAmountX128().ToString())
			uassert.Equal(t, executedAmountIn, fooBefore-foo.BalanceOf(testEscrowAddr))
			uassert.Equal(t, executedAmountOut, bar.BalanceOf(testEscrowAddr)-barBefore)
			uassert.False(t, d.store.IsExecuting(), "the lock is released")
			uassert.Equal(t, tt.expectedNextAmount > 0, d.store.GetScheduledGroups().Size() == 1)

			if tt.expectEndMark {
				mark := group.GetRoundMark(endRound)
				uassert.True(t, group.Round() >= endRound, "the end-round snapshot is valid")
				uassert.Equal(t, group.AccumulatedOutputPerAmountX128().ToString(), mark.AccumulatedOutputPerAmountX128().ToString())
			}
		})
	}
}

func TestExecuteGroupChecksQuotedAmountIn(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name             string
		expectedAmountIn func(amountIn int64) int64
		amountOutMin     func(expectedOut int64) int64
		expectedError    string
	}{
		{
			name:             "floor quoted for the actual input",
			expectedAmountIn: func(amountIn int64) int64 { return amountIn },
			amountOutMin:     func(expectedOut int64) int64 { return expectedOut },
		},
		{
			name:             "no quote and no floor",
			expectedAmountIn: func(int64) int64 { return 0 },
			amountOutMin:     func(int64) int64 { return 0 },
		},
		{
			name:             "floor without a quoted input",
			expectedAmountIn: func(int64) int64 { return 0 },
			amountOutMin:     func(expectedOut int64) int64 { return expectedOut },
			expectedError:    errAmountInMismatch,
		},
		{
			name:             "floor quoted for a larger input",
			expectedAmountIn: func(amountIn int64) int64 { return amountIn * 2 },
			amountOutMin:     func(expectedOut int64) int64 { return expectedOut * 2 },
			expectedError:    errAmountInMismatch,
		},
		{
			name:             "floor quoted for a smaller input",
			expectedAmountIn: func(amountIn int64) int64 { return amountIn / 2 },
			amountOutMin:     func(expectedOut int64) int64 { return expectedOut / 2 },
			expectedError:    errAmountInMismatch,
		},
		{
			name:             "quoted input differs without a floor",
			expectedAmountIn: func(amountIn int64) int64 { return amountIn + 1 },
			amountOutMin:     func(int64) int64 { return 0 },
			expectedError:    errAmountInMismatch,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			createFundedOrder(cur, d, testAliceAddr, 1000, 1)
			skipToDue(d, testGroupID)

			quote := d.GetExecutionQuote(testGroupID)
			expectedAmountIn := tt.expectedAmountIn(quoteInt(quote, "amountIn"))
			amountOutMin := tt.amountOutMin(quoteInt(quote, "expectedAmountOut"))

			execute := func() {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
					d.ExecuteGroup(0, rlm, testGroupID, expectedAmountIn, amountOutMin, 0)
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, execute)
				markClock()
				uassert.Equal(t, uint64(0), mustGroup(d, testGroupID).Round())

				return
			}

			uassert.NotAborts(t, cur, execute)
			markClock()
			uassert.Equal(t, uint64(1), mustGroup(d, testGroupID).Round())
		})
	}
}

func TestExecuteGroupCreditsGrossOutput(cur realm, t *testing.T) {
	ensureStack(cur)

	// A round charges no fee: the whole pool output is credited to the
	// orders, and nothing moves to the protocol fee realm until a payout.
	tests := []struct {
		name             string
		executionFeeRate int64
	}{
		{name: "no fee", executionFeeRate: 0},
		{name: "router default fee", executionFeeRate: 15},
		{name: "one percent", executionFeeRate: 100},
		{name: "router maximum fee", executionFeeRate: pdca.MaxExecutionFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetExecutionFeeRate(tt.executionFeeRate)
			createFundedOrder(cur, d, testAliceAddr, 1000, 1)
			skipToDue(d, testGroupID)

			swapAmountOut := quoteInt(d.GetExecutionQuote(testGroupID), "expectedAmountOut")
			escrowBefore := bar.BalanceOf(testEscrowAddr)
			feeRealmBefore := bar.BalanceOf(testProtocolFeeAddr)

			executedAmountOut := int64(0)

			callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
				_, executedAmountOut = d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
			})
			markClock()

			uassert.Equal(t, swapAmountOut, executedAmountOut)
			uassert.Equal(t, swapAmountOut, bar.BalanceOf(testEscrowAddr)-escrowBefore)
			uassert.Equal(t, feeRealmBefore, bar.BalanceOf(testProtocolFeeAddr))
			uassert.Equal(t, int64(0), d.GetPendingExecutionFeeAmount(testBarPath))

			expectedAccumulator, err := pdca.CalculateOutputPerAmountX128(swapAmountOut, 1000)
			uassert.NoError(t, err)
			uassert.Equal(t, expectedAccumulator.ToString(), mustGroup(d, testGroupID).AccumulatedOutputPerAmountX128().ToString())
		})
	}
}

func TestExecuteGroupForwardsPendingFee(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name            string
		halted          bool // protocol fee collection is halted during the second round
		expectForwarded bool
	}{
		{name: "the next round forwards the payout fee", expectForwarded: true},
		{name: "the fee stays pending while collection is halted", halted: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetExecutionFeeRate(100)
			orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 2)

			executeDue(cur, d, testGroupID)
			callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.Claim(0, rlm, orderID) })

			pending := d.GetPendingExecutionFeeAmount(testBarPath)
			uassert.True(t, pending > 0, "the payout keeps its fee as pending")
			uassert.Equal(t, mustOrder(d, orderID).ExecutionFeeAmount().ToString(), utils.FormatInt(pending))

			setHalted(cur, tt.halted)
			defer setHalted(cur, false)

			feeRealmBefore := bar.BalanceOf(testProtocolFeeAddr)

			executeDue(cur, d, testGroupID)

			if !tt.expectForwarded {
				uassert.Equal(t, pending, d.GetPendingExecutionFeeAmount(testBarPath))
				uassert.Equal(t, feeRealmBefore, bar.BalanceOf(testProtocolFeeAddr))

				return
			}

			uassert.Equal(t, int64(0), d.GetPendingExecutionFeeAmount(testBarPath))
			uassert.Equal(t, pending, bar.BalanceOf(testProtocolFeeAddr)-feeRealmBefore)
		})
	}
}

func TestExecuteGroupAccumulatorOverflow(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)
	createFundedOrder(cur, d, testAliceAddr, 1000, 1)
	mustGroup(d, testGroupID).SetAccumulatedOutputPerAmountX128(u256.MustFromDecimal(testMaxUint256))
	skipToDue(d, testGroupID)

	uassert.AbortsContains(t, cur, errOverflow, func() {
		callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0) })
	})
	markClock()
}

func TestExecuteGroupChargesNoFee(cur realm, t *testing.T) {
	ensureStack(cur)

	// A round charges no fee (the pool swap has no router fee): the whole
	// round input is swapped, the executor is paid nothing, and the orders
	// are credited the whole output. The quote bounds the orders' fees by
	// the highest fee rate of the orders the round sells.
	tests := []struct {
		name             string
		executionFeeRate int64
		executor         address
	}{
		{name: "router default fee", executionFeeRate: defaultExecutionFeeRate, executor: testKeeperAddr},
		{name: "router maximum fee", executionFeeRate: 1_000, executor: testKeeperAddr},
		{name: "no fee", executionFeeRate: 0, executor: testKeeperAddr},
		{name: "another caller", executionFeeRate: 100, executor: testBobAddr},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetExecutionFeeRate(tt.executionFeeRate)
			createFundedOrder(cur, d, testAliceAddr, 10_000, 1)
			skipToDue(d, testGroupID)

			quote := d.GetExecutionQuote(testGroupID)
			swapAmountOut := quoteInt(quote, "expectedAmountOut")
			minOrderAmountOut, err := pdca.CalculateMinNetAmountOut(swapAmountOut, tt.executionFeeRate)
			uassert.NoError(t, err)
			uassert.Equal(t, tt.executionFeeRate, quoteInt(quote, "executionFeeRate"))
			uassert.Equal(t, swapAmountOut-minOrderAmountOut, quoteInt(quote, "expectedExecutionFeeAmount"))
			uassert.Equal(t, minOrderAmountOut, quoteInt(quote, "expectedOrderAmountOut"))

			executorInputBefore := foo.BalanceOf(tt.executor)
			executorOutputBefore := bar.BalanceOf(tt.executor)
			escrowInputBefore := foo.BalanceOf(testEscrowAddr)
			escrowOutputBefore := bar.BalanceOf(testEscrowAddr)
			executedAmountIn, executedAmountOut := int64(0), int64(0)

			callAs(cur, tt.executor, func(_ int, rlm realm) {
				executedAmountIn, executedAmountOut = d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
			})
			markClock()

			uassert.Equal(t, int64(10_000), executedAmountIn)
			uassert.Equal(t, int64(10_000), escrowInputBefore-foo.BalanceOf(testEscrowAddr))
			uassert.Equal(t, executorInputBefore, foo.BalanceOf(tt.executor))
			uassert.Equal(t, executorOutputBefore, bar.BalanceOf(tt.executor))
			uassert.Equal(t, swapAmountOut, executedAmountOut)
			uassert.Equal(t, executedAmountOut, bar.BalanceOf(testEscrowAddr)-escrowOutputBefore)
		})
	}
}

func TestExecuteGroupExecutionGap(cur realm, t *testing.T) {
	ensureStack(cur)

	const slotOffset int64 = 30 // a half-minute slot keeps the gap off the boundary

	tests := []struct {
		name                string
		minExecutionGapRate int64
		lateBlocks          int64 // 5s blocks past the slot
		expectedNextSlots   int64 // slots from the executed slot to the next one
	}{
		{name: "no gap on time", minExecutionGapRate: 0, lateBlocks: 0, expectedNextSlots: 1},
		{name: "no gap late keeps the next slot", minExecutionGapRate: 0, lateBlocks: 11, expectedNextSlots: 1},
		{name: "half gap on time", minExecutionGapRate: 5_000, lateBlocks: 0, expectedNextSlots: 1},
		{name: "half gap with the next slot exactly a gap away", minExecutionGapRate: 5_000, lateBlocks: 6, expectedNextSlots: 1},
		{name: "half gap late skips the next slot", minExecutionGapRate: 5_000, lateBlocks: 7, expectedNextSlots: 2},
		{name: "full gap on time keeps the next slot", minExecutionGapRate: pdca.BasisPointDenominator, lateBlocks: 0, expectedNextSlots: 1},
		{name: "full gap late skips the next slot", minExecutionGapRate: pdca.BasisPointDenominator, lateBlocks: 1, expectedNextSlots: 2},
		{name: "full gap after a missed slot", minExecutionGapRate: pdca.BasisPointDenominator, lateBlocks: 13, expectedNextSlots: 3},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			config := d.store.GetConfig()
			config.SetMinExecutionGapRate(tt.minExecutionGapRate)
			uassert.NoError(t, config.SetSlotStep(intervalMinute, slotOffset))

			// Block times and the slot are multiples of 5s,
			// so the round runs exactly lateBlocks blocks after its slot.
			syncClock()
			fund(cur, testAliceAddr, 3000)
			callAs(cur, testAliceAddr, func(_ int, rlm realm) {
				d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, slotOffset, 1000, 3)
			})

			groupID := pdca.MakeGroupID(testFooPath, testBarPath, intervalMinute, slotOffset)
			scheduled := mustGroup(d, groupID).NextExecutionTimestamp()
			testing.SkipHeights((scheduled-time.Now().Unix())/5 + tt.lateBlocks)
			uassert.Equal(t, scheduled+5*tt.lateBlocks, time.Now().Unix())

			callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, groupID, 0, 0, 0) })
			markClock()

			now := time.Now().Unix()
			next := mustGroup(d, groupID).NextExecutionTimestamp()
			gap, _ := pdca.CalculateMinExecutionGap(intervalMinute, tt.minExecutionGapRate)

			uassert.Equal(t, scheduled+tt.expectedNextSlots*intervalMinute, next)
			uassert.Equal(t, slotOffset, next%intervalMinute, "the next round stays on the slot")
			uassert.True(t, next > now, "the next round is in the future")
			uassert.True(t, next-now >= gap, "the next round is at least the gap away")
		})
	}
}

func TestExecuteGroupRequiresOutputPerOrder(cur realm, t *testing.T) {
	ensureStack(cur)

	// The test pools trade near 1:1, so an order of n units is credited
	// n-1 units of gross output. The check keeps that much after the order's
	// own fee rate, rounded down: n-2 units for a small n at any positive
	// rate below 50%.
	tests := []struct {
		name                string
		amountsPerExecution []int64 // orders of three rounds each
		executionFeeRates   []int64 // the rate each order is created at
		minOrderAmountOut   int64
		cancelLast          bool
		expectedError       string
	}{
		{name: "every order receives output", amountsPerExecution: []int64{1000, 3}, executionFeeRates: []int64{15, 15}},
		{name: "the smallest order receives nothing after its fee", amountsPerExecution: []int64{1000, 2}, executionFeeRates: []int64{15, 15}, expectedError: errInsufficientOrderOutput},
		{name: "without a fee one gross unit is enough", amountsPerExecution: []int64{1000, 2}, executionFeeRates: []int64{0, 0}},
		{name: "a cancelled dust order no longer counts", amountsPerExecution: []int64{1000, 1}, executionFeeRates: []int64{15, 15}, cancelLast: true},
		{name: "zero is raised to one unit", amountsPerExecution: []int64{1000, 2}, executionFeeRates: []int64{15, 15}, minOrderAmountOut: 0, expectedError: errInsufficientOrderOutput},
		{name: "the smallest order receives the minimum", amountsPerExecution: []int64{1000, 5}, executionFeeRates: []int64{15, 15}, minOrderAmountOut: 3},
		{name: "the smallest order receives less than the minimum", amountsPerExecution: []int64{1000, 3}, executionFeeRates: []int64{15, 15}, minOrderAmountOut: 2, expectedError: errInsufficientOrderOutput},
		{name: "the maximum rate", amountsPerExecution: []int64{1000, 3}, executionFeeRates: []int64{1_000, 1_000}},
		// Each order is checked at its own rate: a feeless dust order passes
		// when a larger order of the group pays a fee.
		{name: "a feeless dust order is checked without a fee", amountsPerExecution: []int64{1000, 2}, executionFeeRates: []int64{15, 0}},
		{name: "a dust order is checked at its own fee", amountsPerExecution: []int64{1000, 2}, executionFeeRates: []int64{0, 15}, expectedError: errInsufficientOrderOutput},
		// The smallest order of each rate is checked, not the smallest order
		// at the highest rate of the group.
		{name: "a larger order at a higher rate", amountsPerExecution: []int64{1000, 2, 3}, executionFeeRates: []int64{0, 0, 1_000}},
		{name: "a larger order at a higher rate receives nothing after its fee", amountsPerExecution: []int64{1000, 2, 2}, executionFeeRates: []int64{0, 0, 1_000}, expectedError: errInsufficientOrderOutput},
		{name: "a cancelled order at a higher rate no longer counts", amountsPerExecution: []int64{1000, 2, 2}, executionFeeRates: []int64{0, 0, 1_000}, cancelLast: true},
		{name: "the smallest order of each rate receives output", amountsPerExecution: []int64{1000, 2, 3}, executionFeeRates: []int64{15, 0, 15}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			orderIDs := []uint64{}

			for i, amountPerExecution := range tt.amountsPerExecution {
				d.store.GetConfig().SetExecutionFeeRate(tt.executionFeeRates[i])
				orderIDs = append(orderIDs, createFundedOrder(cur, d, testAliceAddr, amountPerExecution, 3))
			}

			if tt.cancelLast {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.CancelOrder(0, rlm, orderIDs[len(orderIDs)-1]) })
			}

			skipToDue(d, testGroupID)

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, testGroupID, 0, 0, tt.minOrderAmountOut) })
				})
				markClock()

				return
			}

			callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, testGroupID, 0, 0, tt.minOrderAmountOut) })
			markClock()

			for _, orderID := range orderIDs {
				if d.store.GetOrders().Has(pdca.OrderKey(orderID)) {
					uassert.True(t, d.GetClaimableAmount(orderID) >= tt.minOrderAmountOut, "every order is credited the minimum")
					uassert.True(t, d.GetClaimableAmount(orderID) >= minOrderAmountOutFloor, "every order is credited output")
				}
			}
		})
	}
}

func TestExecuteGroupPrunesFinishedOrderAmounts(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)

	finishedOrderID := createFundedOrder(cur, d, testAliceAddr, 3, 1)
	createFundedOrder(cur, d, testBobAddr, 1000, 3)

	executeDue(cur, d, testGroupID)
	uassert.Equal(t, 2, d.store.GetOrderAmountsByGroup().Size())

	// The finished order is still unpaid, but no longer sells.
	executeDue(cur, d, testGroupID)
	uassert.Equal(t, 1, d.store.GetOrderAmountsByGroup().Size())

	callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.Claim(0, rlm, finishedOrderID) })
	uassert.False(t, d.store.GetOrders().Has(pdca.OrderKey(finishedOrderID)), "the finished order completes")
	uassert.Equal(t, 1, d.store.GetOrderAmountsByGroup().Size())
}

func TestGetExecutionQuoteReportsMinAmountPerExecution(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)

	uassert.Equal(t, int64(0), quoteInt(d.GetExecutionQuote(seedGroup(d, testFooPath, testBarPath, 0, time.Now().Unix())), "minAmountPerExecution"))

	createFundedOrder(cur, d, testAliceAddr, 1000, 3)
	createFundedOrder(cur, d, testBobAddr, 500, 1)
	uassert.Equal(t, int64(500), quoteInt(d.GetExecutionQuote(testGroupID), "minAmountPerExecution"))

	executeDue(cur, d, testGroupID)

	// The finished order stays indexed until a round prunes it,
	// but the quote skips it without writing.
	uassert.Equal(t, int64(1000), quoteInt(d.GetExecutionQuote(testGroupID), "minAmountPerExecution"))
	uassert.Equal(t, 2, d.store.GetOrderAmountsByGroup().Size())
}

func TestExecuteGroupSwapsDirectlyOnThePool(cur realm, t *testing.T) {
	ensureStack(cur)

	d := newTestDCAOrder(cur)
	createFundedOrder(cur, d, testAliceAddr, 1_000, 2)
	skipToDue(d, testGroupID)

	// The round output is the whole pool quote:
	// no router fee is taken on the pool swap, and orders pay their
	// execution fees when paid out.
	selectedPool, _ := selectPool(whitelist.GetWhitelistedPools(whitelist.TargetDCA), testLoosePriceLimit(), 0, defaultMaxPairPriceLimitAge, testFooPath, testBarPath, 1_000, false)
	uassert.True(t, selectedPool != nil, "the round has a pool")

	quotedAmountOut, _, err := quoteExactIn(testFooPath, testBarPath, selectedPool.fee, selectedPool.sqrtPriceLimitX96, 1_000)
	uassert.NoError(t, err)

	escrowInputBefore := foo.BalanceOf(testEscrowAddr)
	escrowOutputBefore := bar.BalanceOf(testEscrowAddr)

	executedAmountIn, executedAmountOut := int64(0), int64(0)

	callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
		executedAmountIn, executedAmountOut = d.ExecuteGroup(0, rlm, testGroupID, 0, 0, 0)
	})
	markClock()

	uassert.Equal(t, int64(1_000), executedAmountIn)
	uassert.Equal(t, quotedAmountOut, executedAmountOut)
	uassert.Equal(t, int64(-1_000), foo.BalanceOf(testEscrowAddr)-escrowInputBefore)
	uassert.True(t, bar.BalanceOf(testEscrowAddr)-escrowOutputBefore >= executedAmountOut, "the escrow receives the pool output")
}

func TestExecuteGroupRejectsOutputBelowAmountOutMinAfterSwap(cur realm, t *testing.T) {
	ensureStack(cur)

	d := newTestDCAOrder(cur)
	createFundedOrder(cur, d, testAliceAddr, 1_000, 1)
	skipToDue(d, testGroupID)

	quotedAmountOut := quoteReferenceAmountOut(whitelist.GetWhitelistedPools(whitelist.TargetDCA), testLoosePriceLimit(), 0, defaultMaxPairPriceLimitAge, testFooPath, testBarPath, 1_000)
	uassert.True(t, quotedAmountOut > 0, "the round is quoted")

	// One unit above the pool output reverts the round after the swap.
	uassert.AbortsContains(t, cur, errInsufficientSwapOutput, func() {
		callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
			d.ExecuteGroup(0, rlm, testGroupID, 1_000, quotedAmountOut+1, 0)
		})
	})
	markClock()
}
