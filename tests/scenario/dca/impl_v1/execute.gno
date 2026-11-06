package impl

import (
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/utils/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/router"
)

// ExecuteGroup sells one round of a group through the router,
// deducts the execution fee from the swap output, as the router does with its
// swap fee, and credits the rest to the group accumulator.
// Only keepers allowed by gno.land/r/gnoswap/order/keeper may call it
// (DCAKeeperRole at deployment): the schedule and the swap result are checked on-chain,
// and a failed swap reverts so the round can be retried.
// minOrderAmountOut, raised to minOrderAmountOutFloor, is the least output
// every order of the round must be credited.
func (d *dcaOrderImpl) ExecuteGroup(
	_ int,
	rlm realm,
	groupID string,
	expectedAmountIn int64,
	amountOutMin int64,
	minOrderAmountOut int64,
) (int64, int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	assertIsNotHalted(halt.OperationExecute)
	d.assertIsNotExecuting()

	if amountOutMin < 0 || expectedAmountIn < 0 || minOrderAmountOut < 0 {
		panic(makeErrorWithDetails(
			errInvalidAmount,
			ufmt.Sprintf(
				"expectedAmountIn(%d) amountOutMin(%d) minOrderAmountOut(%d)",
				expectedAmountIn, amountOutMin, minOrderAmountOut,
			),
		).Error())
	}

	if minOrderAmountOut < minOrderAmountOutFloor {
		minOrderAmountOut = minOrderAmountOutFloor
	}

	prev := rlm.Previous()
	assertIsAuthorizedKeeper(rlm.PkgPath(), prev.Address())

	group, err := d.getGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	currentTimestamp := time.Now().Unix()

	result, err := d.executeGroupRound(0, rlm, group, expectedAmountIn, amountOutMin, minOrderAmountOut, currentTimestamp)
	if err != nil {
		panic(err.Error())
	}

	emitGroupExecuted(prev.Address(), prev.PkgPath(), group, result)

	if result.executionFeeAmount > 0 || result.forwardedExecutionFeeAmount > 0 || result.pendingExecutionFeeAmount > 0 {
		emitExecutionFeeCollected(
			prev.Address(),
			prev.PkgPath(),
			group,
			result.executionFeeAmount,
			result.forwardedExecutionFeeAmount,
			result.pendingExecutionFeeAmount,
		)
	}

	return result.executedAmountIn, result.executedAmountOut
}

// groupRoundResult describes one executed round.
type groupRoundResult struct {
	poolPath           string
	scheduledTimestamp int64
	executionTimestamp int64
	executedAmountIn   int64 // input sold, the group orderAmount
	swapAmountOut      int64 // router output, after the router fee
	executionFeeAmount int64 // execution fee deducted from swapAmountOut
	executedAmountOut  int64 // output credited to the orders
	executionFeeRate   int64 // basis points applied to swapAmountOut
	endedOrderAmount   int64 // orderAmount of the orders whose last round this was

	forwardedExecutionFeeAmount int64 // sent to the protocol fee realm, pending included
	pendingExecutionFeeAmount   int64 // held by this realm for a later round
}

// executeGroupRound runs the group's next round: it checks the schedule
// and the quoted input, picks the pool, swaps the whole round input,
// deducts the execution fee, and credits the accumulator.
//
// The execution fee is executionFeeRate of the router output (swapAmountOut),
// in outputToken, taken after the swap like the router's own swap fee and
// forwarded to the protocol fee realm. It is the only fee a round charges;
// the rest is credited per unit of the round input.
//
// The execution fee is taken here, once per round on the group's total output,
// rather than when orders are paid:
// every payout path (Claim, ClaimGroupOrders, CancelOrder) then reads the
// same net accumulator, a rate change applies only to later rounds,
// and the fee costs one transfer per round instead of one per order.
//
// Every order of the round must be credited at least minOrderAmountOut of
// output. A round that cannot pay its smallest order that much is treated as
// lacking liquidity: it reverts, like a failed swap, so it can be retried.
//
// Checks-effects-interactions:
// the round, schedule, and next orderAmount are written before the router
// call, and an execution lock blocks re-entry while the swap and the
// execution fee transfer run.
// Only the swap-dependent accumulator is written after the swap.
func (d *dcaOrderImpl) executeGroupRound(
	_ int,
	rlm realm,
	group *pdca.Group,
	expectedAmountIn,
	amountOutMin,
	minOrderAmountOut,
	currentTimestamp int64,
) (groupRoundResult, error) {
	config := d.store.GetConfig()

	orderAmount := group.OrderAmount()
	if orderAmount <= 0 {
		return groupRoundResult{}, makeErrorWithDetails(errGroupNotExecutable, ufmt.Sprintf("groupId(%s) has no active order amount", group.ID()))
	}

	// Check the schedule first,
	// so a round already run by someone else reports "not executable".
	scheduledTimestamp := group.NextExecutionTimestamp()
	if currentTimestamp < scheduledTimestamp {
		return groupRoundResult{}, makeErrorWithDetails(
			errGroupNotExecutable,
			ufmt.Sprintf("groupId(%s) next execution at %d, now %d", group.ID(), scheduledTimestamp, currentTimestamp),
		)
	}

	// Orders may join or leave between the keeper's quote and inclusion;
	// the keeper then quotes again.
	assertIsQuotedAmountIn(group, expectedAmountIn, amountOutMin)

	selectedPool, err := selectRoundPool(d.store.GetWhitelistedPools(), group, orderAmount)
	if err != nil {
		return groupRoundResult{}, err
	}

	// Effects independent of the swap result.
	round := gnsmath.SafeAddUint64(group.Round(), 1)

	group.SetRound(round)

	// Orders ending at this round stop selling from the next round.
	roundMark := group.GetRoundMark(round)

	endedOrderAmount := int64(0)
	if roundMark != nil {
		endedOrderAmount = roundMark.OrderAmount()
	}

	// Move to the next slot without the ended order amount,
	// at least the execution gap after now.
	// A group with no order amount left drops out of the schedule index.
	minExecutionGap, err := pdca.CalculateMinExecutionGap(group.Interval(), config.MinExecutionGapRate())
	if err != nil {
		return groupRoundResult{}, err
	}

	nextExecutionTimestamp, err := pdca.CalculateNextExecutionTimestampWithGap(scheduledTimestamp, currentTimestamp, group.Interval(), minExecutionGap)
	if err != nil {
		return groupRoundResult{}, err
	}

	nextOrderAmount := gnsmath.SafeSubInt64(orderAmount, endedOrderAmount)
	if err := d.rescheduleGroup(group, nextOrderAmount, nextExecutionTimestamp); err != nil {
		return groupRoundResult{}, err
	}

	// Payouts grow with amountPerExecution,
	// so the smallest order of the round bounds every order's output.
	minAmountPerExecution, found := d.getMinAmountPerExecution(group, round, true)
	if !found {
		return groupRoundResult{}, makeErrorWithDetails(
			errInvalidState,
			ufmt.Sprintf("groupId(%s) has no indexed order for round %d", group.ID(), round),
		)
	}

	if err := d.store.SetExecuting(0, rlm, true); err != nil {
		return groupRoundResult{}, err
	}

	swapAmountOut, err := swapExactIn(0, rlm, group, selectedPool.fee, orderAmount, amountOutMin, currentTimestamp)
	if err != nil {
		return groupRoundResult{}, err
	}

	executionFeeRate := config.ExecutionFeeRate()

	executionFeeAmount, err := pdca.CalculateExecutionFeeAmount(swapAmountOut, executionFeeRate)
	if err != nil {
		return groupRoundResult{}, err
	}

	executedAmountOut := gnsmath.SafeSubInt64(swapAmountOut, executionFeeAmount)

	outputPerAmountX128, err := pdca.CalculateOutputPerAmountX128(executedAmountOut, orderAmount)
	if err != nil {
		return groupRoundResult{}, err
	}

	if err := assertIsSufficientOrderOutput(group, minAmountPerExecution, minOrderAmountOut, outputPerAmountX128, executedAmountOut, orderAmount); err != nil {
		return groupRoundResult{}, err
	}

	accumulatedOutputPerAmountX128, overflow := u256.Zero().AddOverflow(group.AccumulatedOutputPerAmountX128(), outputPerAmountX128)
	if overflow {
		return groupRoundResult{}, makeErrorWithDetails(errOverflow, "accumulator overflow")
	}

	group.SetAccumulatedOutputPerAmountX128(accumulatedOutputPerAmountX128)

	if roundMark != nil {
		roundMark.SnapshotAccumulatedOutputPerAmountX128(accumulatedOutputPerAmountX128)
	}

	forwardedExecutionFeeAmount, pendingExecutionFeeAmount := d.collectExecutionFee(0, rlm, group.OutputToken(), executionFeeAmount)

	if err := d.store.SetExecuting(0, rlm, false); err != nil {
		return groupRoundResult{}, err
	}

	return groupRoundResult{
		poolPath:                    selectedPool.poolPath,
		scheduledTimestamp:          scheduledTimestamp,
		executionTimestamp:          currentTimestamp,
		executedAmountIn:            orderAmount,
		swapAmountOut:               swapAmountOut,
		executionFeeAmount:          executionFeeAmount,
		executedAmountOut:           executedAmountOut,
		executionFeeRate:            executionFeeRate,
		endedOrderAmount:            endedOrderAmount,
		forwardedExecutionFeeAmount: forwardedExecutionFeeAmount,
		pendingExecutionFeeAmount:   pendingExecutionFeeAmount,
	}, nil
}

// assertIsSufficientOrderOutput checks that the round credits an order of
// minAmountPerExecution, the smallest of the round, at least
// minOrderAmountOut of output, computed as its payout is: an order's payout
// only grows with amountPerExecution, so every order of the round then
// receives that much.
func assertIsSufficientOrderOutput(
	group *pdca.Group,
	minAmountPerExecution int64,
	minOrderAmountOut int64,
	outputPerAmountX128 *u256.Uint,
	executedAmountOut int64,
	orderAmount int64,
) error {
	smallestOrderAmountOut, err := pdca.CalculateOwedAmount(minAmountPerExecution, outputPerAmountX128, u256.Zero())
	if err != nil {
		return makeErrorWithDetails(errInvalidState, err.Error())
	}

	if smallestOrderAmountOut.Lt(u256.NewUint(uint64(minOrderAmountOut))) {
		return makeErrorWithDetails(
			errInsufficientOrderOutput,
			ufmt.Sprintf(
				"groupId(%s) amountPerExecution(%d) receives %s, below minOrderAmountOut(%d), of executedAmountOut(%d) for orderAmount(%d)",
				group.ID(), minAmountPerExecution, smallestOrderAmountOut.ToString(), minOrderAmountOut, executedAmountOut, orderAmount,
			),
		)
	}

	return nil
}

// swapExactIn sells amountIn through the single-hop route on the pair's pool
// of fee tier fee, and returns the output received.
// The router result is checked against the realm's balance changes.
func swapExactIn(_ int, rlm realm, group *pdca.Group, fee uint32, amountIn int64, amountOutMin int64, currentTimestamp int64) (int64, error) {
	selfAddress := rlm.Address()
	inputToken := group.InputToken()
	outputToken := group.OutputToken()
	route := inputToken + ":" + outputToken + ":" + utils.FormatUint(uint64(fee))

	routerAddress := access.MustGetAddress(prbac.ROLE_ROUTER.String())

	inputBalanceBefore := common.BalanceOf(inputToken, selfAddress)
	outputBalanceBefore := common.BalanceOf(outputToken, selfAddress)

	common.SafeGRC20Approve(0, rlm, inputToken, routerAddress, amountIn)

	routerAmountIn, routerAmountOut := router.ExactInSingleSwapRoute(
		cross(rlm),
		inputToken,
		outputToken,
		utils.FormatInt(amountIn),
		route,
		utils.FormatInt(amountOutMin), // checked by the router after its fee
		"0",                           // no price limit: full input must be used
		currentTimestamp,
		"",
	)

	// Never leave a router allowance on escrowed funds.
	common.SafeGRC20Approve(0, rlm, inputToken, routerAddress, 0)

	spentAmount := inputBalanceBefore - common.BalanceOf(inputToken, selfAddress)
	receivedAmount := common.BalanceOf(outputToken, selfAddress) - outputBalanceBefore

	if spentAmount != amountIn || utils.SafeParseInt64(routerAmountIn) != amountIn {
		return 0, makeErrorWithDetails(
			errSwapMismatch,
			ufmt.Sprintf("input spent(%d) router(%s) expected(%d)", spentAmount, routerAmountIn, amountIn),
		)
	}

	if receivedAmount < 0 || utils.SafeParseInt64(routerAmountOut) != receivedAmount {
		return 0, makeErrorWithDetails(
			errSwapMismatch,
			ufmt.Sprintf("output received(%d) router(%s)", receivedAmount, routerAmountOut),
		)
	}

	return receivedAmount, nil
}
