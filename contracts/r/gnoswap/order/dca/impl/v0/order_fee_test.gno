package impl

import (
	"strings"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/utils/v1"
	uassert "gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/ufmt/v0"
	urequire "gno.land/p/nt/urequire/v0"

	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/onbloc/bar"
)

// expectedPayout returns the gross output an order accrued, the execution
// fee its next payout charges, and the net amount the owner receives,
// computed from the stored order and group as an indexer would.
func expectedPayout(t *testing.T, d *dcaOrderImpl, orderID uint64) (int64, int64, int64) {
	order := mustOrder(d, orderID)
	group := mustGroup(d, order.GroupID())

	endAccumulatedX128, _, err := getOrderEndAccumulatedOutputPerAmountX128(order, group)
	urequire.NoError(t, err)

	grossAmount, err := pdca.CalculatePayout(order.AmountPerExecution(), endAccumulatedX128, order.DebtX128())
	urequire.NoError(t, err)

	paidGrossAmount := u256.Zero().Add(order.ClaimedAmount(), order.ExecutionFeeAmount())
	executionFeeAmount, err := pdca.CalculatePayoutExecutionFeeAmount(paidGrossAmount, grossAmount, order.ExecutionFeeRate())
	urequire.NoError(t, err)

	return grossAmount, executionFeeAmount, grossAmount - executionFeeAmount
}

// lifetimeExecutionFee returns fee(totalGross) of an order paid
// totalGross gross output at executionFeeRate.
func lifetimeExecutionFee(t *testing.T, totalGross int64, executionFeeRate int64) string {
	executionFeeAmount, err := pdca.CalculateExecutionFeeAmount(totalGross, executionFeeRate)
	urequire.NoError(t, err)

	return utils.FormatInt(executionFeeAmount)
}

func TestCreateOrderSnapshotsExecutionFeeRate(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)

	d.store.GetConfig().SetExecutionFeeRate(15)
	firstOrderID := createFundedOrder(cur, d, testAliceAddr, 1000, 3)

	// Raising the rate only affects orders created afterwards.
	callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.SetExecutionFeeRate(0, rlm, 300) })
	secondOrderID := createFundedOrder(cur, d, testBobAddr, 1000, 3)

	uassert.Equal(t, int64(15), mustOrder(d, firstOrderID).ExecutionFeeRate())
	uassert.Equal(t, int64(300), mustOrder(d, secondOrderID).ExecutionFeeRate())

	executeDue(cur, d, testGroupID)

	// Equal orders accrue the same gross output and pay their own rates.
	firstGross, firstFee, firstNet := expectedPayout(t, d, firstOrderID)
	secondGross, secondFee, secondNet := expectedPayout(t, d, secondOrderID)
	uassert.Equal(t, firstGross, secondGross)
	uassert.True(t, firstFee < secondFee, "the earlier order keeps its lower rate")
	uassert.Equal(t, firstNet, d.GetClaimableAmount(firstOrderID))
	uassert.Equal(t, secondNet, d.GetClaimableAmount(secondOrderID))

	claimed := int64(0)

	callAs(cur, testAliceAddr, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, firstOrderID) })
	uassert.Equal(t, firstNet, claimed)

	callAs(cur, testBobAddr, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, secondOrderID) })
	uassert.Equal(t, secondNet, claimed)

	uassert.Equal(t, firstFee+secondFee, d.GetPendingExecutionFeeAmount(testBarPath))
}

func TestFeeRateMinAmounts(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)

	createAt := func(owner address, executionFeeRate int64, amountPerExecution int64, executionCount int64) uint64 {
		d.store.GetConfig().SetExecutionFeeRate(executionFeeRate)
		return createFundedOrder(cur, d, owner, amountPerExecution, executionCount)
	}

	// nextRound formats the smallest order of each rate the next round sells.
	nextRound := func() string {
		group := mustGroup(d, testGroupID)

		s := ""
		for _, minAmount := range d.getFeeRateMinAmounts(group, group.Round()+1, false) {
			s += ufmt.Sprintf("%d:%d ", minAmount.executionFeeRate, minAmount.minAmountPerExecution)
		}

		return s
	}

	highRateOrderID := createAt(testAliceAddr, 300, 500, 3)
	createAt(testBobAddr, 15, 2_000, 3)
	createAt(testBobAddr, 15, 1_000, 3)
	createAt(testAliceAddr, 100, 700, 1)

	uassert.Equal(t, "15:1000 100:700 300:500 ", nextRound(), "the smallest order of each rate, by ascending rate")

	quote := d.GetExecutionQuote(testGroupID)
	uassert.Equal(t, int64(300), quoteInt(quote, "executionFeeRate"))
	uassert.Equal(t, int64(500), quoteInt(quote, "minAmountPerExecution"))
	uassert.Equal(t, 3, strings.Count(quote, `"minAmountPerExecution"`)-1, "one entry per fee rate")

	// The least output of the smallest orders, each net of its own rate.
	outputPerAmountX128, err := pdca.CalculateOutputPerAmountX128(quoteInt(quote, "expectedAmountOut"), quoteInt(quote, "amountIn"))
	urequire.NoError(t, err)

	expectedMinOrderAmountOut := int64(0)

	for i, minAmount := range d.getFeeRateMinAmounts(mustGroup(d, testGroupID), mustGroup(d, testGroupID).Round()+1, false) {
		orderAmountOut, err := calculateMinOrderAmountOut(minAmount, outputPerAmountX128)
		urequire.NoError(t, err)

		if i == 0 || orderAmountOut < expectedMinOrderAmountOut {
			expectedMinOrderAmountOut = orderAmountOut
		}
	}

	uassert.True(t, expectedMinOrderAmountOut > 0)
	uassert.Equal(t, expectedMinOrderAmountOut, quoteInt(quote, "expectedMinOrderAmountOut"))

	// A leaving order no longer bounds the round, while others still sell.
	callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.CancelOrder(0, rlm, highRateOrderID) })
	uassert.Equal(t, "15:1000 100:700 ", nextRound())
	uassert.Equal(t, int64(100), quoteInt(d.GetExecutionQuote(testGroupID), "executionFeeRate"), "the rate follows the orders still selling")

	// A finished order is skipped while it is still unpaid.
	executeDue(cur, d, testGroupID)
	uassert.Equal(t, "15:1000 ", nextRound())
	uassert.Equal(t, int64(15), quoteInt(d.GetExecutionQuote(testGroupID), "executionFeeRate"))
	uassert.Equal(t, int64(1_000), quoteInt(d.GetExecutionQuote(testGroupID), "minAmountPerExecution"))
}

func TestClaimChargesCumulativeExecutionFee(cur realm, t *testing.T) {
	ensureStack(cur)

	// Small rounds accrue less than one unit of fee each at 15 basis points:
	// charging the cumulative fee still collects it over the payouts.
	tests := []struct {
		name               string
		executionFeeRate   int64
		amountPerExecution int64
	}{
		{name: "payouts below one unit of fee", executionFeeRate: 15, amountPerExecution: 600},
		{name: "default rate", executionFeeRate: defaultExecutionFeeRate, amountPerExecution: 20_000},
		{name: "maximum rate", executionFeeRate: pdca.MaxExecutionFeeRate, amountPerExecution: 2_000},
		{name: "no fee", executionFeeRate: 0, amountPerExecution: 2_000},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetExecutionFeeRate(tt.executionFeeRate)
			orderID := createFundedOrder(cur, d, testAliceAddr, tt.amountPerExecution, 4)
			feeRealmBefore := bar.BalanceOf(testProtocolFeeAddr)

			totalGross, totalFee, totalNet := int64(0), int64(0), int64(0)

			for round := 0; round < 4; round++ {
				executeDue(cur, d, testGroupID)

				grossAmount, executionFeeAmount, netAmount := expectedPayout(t, d, orderID)
				uassert.Equal(t, netAmount, d.GetClaimableAmount(orderID))

				ownerBefore := bar.BalanceOf(testAliceAddr)
				pendingBefore := d.GetPendingExecutionFeeAmount(testBarPath)
				claimed := int64(0)

				callAs(cur, testAliceAddr, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, orderID) })

				uassert.Equal(t, netAmount, claimed)
				uassert.Equal(t, netAmount, bar.BalanceOf(testAliceAddr)-ownerBefore)
				uassert.Equal(t, executionFeeAmount, d.GetPendingExecutionFeeAmount(testBarPath)-pendingBefore)

				totalGross += grossAmount
				totalFee += executionFeeAmount
				totalNet += netAmount

				if round < 3 {
					order := mustOrder(d, orderID)
					uassert.Equal(t, utils.FormatInt(totalNet), order.ClaimedAmount().ToString())
					uassert.Equal(t, utils.FormatInt(totalFee), order.ExecutionFeeAmount().ToString())
					uassert.Equal(t, lifetimeExecutionFee(t, totalGross, tt.executionFeeRate), order.ExecutionFeeAmount().ToString())
				}
			}

			uassert.False(t, d.ExistsOrder(orderID), "the order completes")
			uassert.Equal(t, lifetimeExecutionFee(t, totalGross, tt.executionFeeRate), utils.FormatInt(totalFee))
			// Each round forwards the fee pending from the earlier payouts.
			forwardedAmount := bar.BalanceOf(testProtocolFeeAddr) - feeRealmBefore
			uassert.Equal(t, totalFee, forwardedAmount+d.GetPendingExecutionFeeAmount(testBarPath))
		})
	}
}

func TestCancelOrderChargesExecutionFee(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name  string
		force bool
	}{
		{name: "owner cancels"},
		{name: "keeper force cancels", force: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			d.store.GetConfig().SetExecutionFeeRate(100)
			orderID := createFundedOrder(cur, d, testAliceAddr, 3_000, 3)

			executeDue(cur, d, testGroupID)

			_, executionFeeAmount, netAmount := expectedPayout(t, d, orderID)
			uassert.True(t, executionFeeAmount > 0, "the round accrued a fee")

			ownerOutputBefore := bar.BalanceOf(testAliceAddr)
			refunded, claimed := int64(0), int64(0)

			if tt.force {
				testing.SetRealm(testing.NewUserRealm(testAdminAddr))
				keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorForceCancelOrder, keeper.DCAKeeperRole)
				grantTestKeeper(cur, keeper.DCAKeeperRole)

				defer resetWhitelistWiring(cur)

				// Raising the token minimum makes the order eligible.
				d.store.GetTokenMinAmountsPerExecution().Set(testFooPath, int64(3_001))

				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { refunded, claimed = d.ForceCancelOrder(0, rlm, orderID) })
			} else {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) { refunded, claimed = d.CancelOrder(0, rlm, orderID) })
			}

			uassert.Equal(t, int64(6_000), refunded, "the unsold input carries no fee")
			uassert.Equal(t, netAmount, claimed)
			uassert.Equal(t, netAmount, bar.BalanceOf(testAliceAddr)-ownerOutputBefore)
			uassert.Equal(t, executionFeeAmount, d.GetPendingExecutionFeeAmount(testBarPath))
		})
	}
}

func TestClaimGroupOrdersChargesEachOrdersFee(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)

	rates := []int64{0, 15, 300, pdca.MaxExecutionFeeRate}
	orderIDs := []uint64{}

	for _, rate := range rates {
		d.store.GetConfig().SetExecutionFeeRate(rate)
		orderIDs = append(orderIDs, createFundedOrder(cur, d, testAliceAddr, 2_000, 2))
	}

	executeDue(cur, d, testGroupID)

	expectedFee := int64(0)
	expectedNet := int64(0)

	for i, orderID := range orderIDs {
		_, executionFeeAmount, netAmount := expectedPayout(t, d, orderID)
		uassert.Equal(t, rates[i] > 0, executionFeeAmount > 0)

		expectedFee += executionFeeAmount
		expectedNet += netAmount
	}

	ownerBefore := bar.BalanceOf(testAliceAddr)

	callAs(cur, testBobAddr, func(_ int, rlm realm) { d.ClaimGroupOrders(0, rlm, testGroupID, 0, len(orderIDs)) })

	uassert.Equal(t, expectedNet, bar.BalanceOf(testAliceAddr)-ownerBefore)
	uassert.Equal(t, expectedFee, d.GetPendingExecutionFeeAmount(testBarPath))

	for i, orderID := range orderIDs {
		order := mustOrder(d, orderID)
		uassert.Equal(t, rates[i], order.ExecutionFeeRate())
		uassert.Equal(t, lifetimeExecutionFee(t, int64(order.PaidGrossAmount().Uint64()), rates[i]), order.ExecutionFeeAmount().ToString())
	}
}

func TestPayoutsDoNotCallTheProtocolFeeRealm(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)
	d.store.GetConfig().SetExecutionFeeRate(100)
	orderID := createFundedOrder(cur, d, testAliceAddr, 3_000, 2)

	executeDue(cur, d, testGroupID)

	_, executionFeeAmount, netAmount := expectedPayout(t, d, orderID)
	feeRealmBefore := bar.BalanceOf(testProtocolFeeAddr)

	// A payout only records the fee as pending, so a halted protocol fee
	// collection never blocks withdrawals.
	setHalted(cur, true)
	defer setHalted(cur, false)

	claimed := int64(0)

	callAs(cur, testAliceAddr, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, orderID) })

	uassert.Equal(t, netAmount, claimed)
	uassert.Equal(t, executionFeeAmount, d.GetPendingExecutionFeeAmount(testBarPath))
	uassert.Equal(t, feeRealmBefore, bar.BalanceOf(testProtocolFeeAddr))
}

func TestCollectPendingExecutionFee(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name              string
		pendingAmount     int64
		feeHalted         bool // protocol fee collection is halted
		withdrawHalted    bool // the DCA withdraw operation is halted
		expectedForwarded int64
		expectedPending   int64
		expectedError     string
	}{
		{name: "nothing pending", pendingAmount: 0},
		{name: "forwards the pending fee", pendingAmount: 70, expectedForwarded: 70},
		{name: "keeps the fee while collection is halted", pendingAmount: 70, feeHalted: true, expectedPending: 70},
		{name: "rejected while withdrawals are halted", pendingAmount: 70, withdrawHalted: true, expectedPending: 70, expectedError: errHalted},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)

			if tt.pendingAmount > 0 {
				testing.SetRealm(testing.NewUserRealm(testAdminAddr))
				bar.Transfer(cross(cur), testEscrowAddr, tt.pendingAmount)
				d.store.GetPendingExecutionFees().Set(testBarPath, tt.pendingAmount)
			}

			setHalted(cur, tt.feeHalted)
			defer setHalted(cur, false)

			withdrawHalt := []orderHalt{{target: halt.TargetDCA, operation: halt.OperationWithdraw}}

			setOrderHalts(cur, withdrawHalt, tt.withdrawHalted)
			defer setOrderHalts(cur, withdrawHalt, false)

			feeRealmBefore := bar.BalanceOf(testProtocolFeeAddr)
			forwarded, pending := int64(-1), int64(-1)

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					callAs(cur, testBobAddr, func(_ int, rlm realm) { d.CollectPendingExecutionFee(0, rlm, testBarPath) })
				})
			} else {
				callAs(cur, testBobAddr, func(_ int, rlm realm) {
					forwarded, pending = d.CollectPendingExecutionFee(0, rlm, testBarPath)
				})

				uassert.Equal(t, tt.expectedForwarded, forwarded)
				uassert.Equal(t, tt.expectedPending, pending)
			}

			uassert.Equal(t, tt.expectedPending, d.GetPendingExecutionFeeAmount(testBarPath))
			uassert.Equal(t, tt.expectedForwarded, bar.BalanceOf(testProtocolFeeAddr)-feeRealmBefore)
			uassert.False(t, d.store.IsExecuting(), "the execution lock is released")
			uassert.Equal(t, int64(0), bar.Allowance(testEscrowAddr, testProtocolFeeAddr))
		})
	}
}
