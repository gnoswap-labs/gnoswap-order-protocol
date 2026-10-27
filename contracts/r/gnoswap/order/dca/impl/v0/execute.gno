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

// ExecuteGroup pays the execution fee to the caller from the round input,
// sells the rest of the round through the router,
// deducts the protocol fee from the output,
// and credits the rest to the group accumulator.
// Anyone may call it unless gno.land/r/gnoswap/order/keeper restricts it to a
// keeper role: the schedule and the swap result are checked on-chain,
// and a failed swap reverts so the round can be retried.
func (d *dcaOrderImpl) ExecuteGroup(_ int, rlm realm, groupID string, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	// Owners cannot cancel while withdrawals are halted,
	// so do not keep selling their escrow either.
	assertIsNotHalted(halt.OperationExecute, halt.OperationWithdraw)
	d.assertIsNotExecuting()

	if amountOutMin < 0 || expectedAmountIn < 0 {
		panic(makeErrorWithDetails(
			errInvalidAmount,
			ufmt.Sprintf("expectedAmountIn(%d) amountOutMin(%d)", expectedAmountIn, amountOutMin),
		).Error())
	}

	prev := rlm.Previous()
	assertIsAuthorizedKeeper(rlm.PkgPath(), prev.Address())

	group, err := d.getGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	currentTimestamp := time.Now().Unix()

	result, err := d.executeGroupRound(0, rlm, prev.Address(), group, expectedAmountIn, amountOutMin, currentTimestamp)
	if err != nil {
		panic(err.Error())
	}

	emitGroupExecuted(prev.Address(), prev.PkgPath(), group, result)
	if result.protocolFeeAmount > 0 || result.forwardedProtocolFeeAmount > 0 || result.pendingProtocolFeeAmount > 0 {
		emitProtocolFeeCollected(
			prev.Address(),
			prev.PkgPath(),
			group,
			result.protocolFeeAmount,
			result.forwardedProtocolFeeAmount,
			result.pendingProtocolFeeAmount,
		)
	}

	return result.executedAmountIn, result.executedAmountOut
}

// groupRoundResult describes one executed round.
type groupRoundResult struct {
	poolPath           string
	scheduledTimestamp int64
	executionTimestamp int64
	executedAmountIn   int64 // input taken from the orders, the group orderAmount
	executionFeeAmount int64 // paid to the executor from executedAmountIn
	swapAmountIn       int64 // input sold, executedAmountIn - executionFeeAmount
	swapAmountOut      int64 // router output, after the router fee
	protocolFeeAmount  int64 // protocol fee deducted from swapAmountOut
	executedAmountOut  int64 // output credited to the orders
	executionFeeRate   int64 // basis points applied to executedAmountIn
	protocolFeeRate    int64 // basis points applied to swapAmountOut
	endedOrderAmount   int64 // orderAmount of the orders whose last round this was

	forwardedProtocolFeeAmount int64 // sent to the protocol fee realm, pending included
	pendingProtocolFeeAmount   int64 // held by this realm for a later round
}

// executeGroupRound runs the group's next round: it checks the schedule,
// picks the pool, swaps, deducts the protocol fee,
// credits the accumulator, and pays the executor's fee.
//
// Fees apply in this order, each on a different token:
//  1. execution fee: executionFeeRate of the round input (orderAmount),
//     in inputToken, paid to the executor; only the rest is swapped
//  2. protocol fee: protocolFeeRate of the router output (swapAmountOut),
//     in outputToken, forwarded to the protocol fee realm
//
// The rest of the output is credited per unit of the full round input,
// so orders bear both fees in proportion to their orderAmount.
//
// The protocol fee is taken here, once per round on the group's total output,
// rather than when orders are paid:
// every payout path (Claim, ClaimGroupOrders, CancelOrder) then reads the
// same net accumulator, a rate change applies only to later rounds,
// and the fee costs one transfer per round instead of one per order.
//
// Checks-effects-interactions:
// the round, schedule, and next orderAmount are written before the router
// call, and an execution lock blocks re-entry while the swap and the
// execution and protocol fee transfers run.
// Only the swap-dependent accumulator is written after the swap.
func (d *dcaOrderImpl) executeGroupRound(
	_ int,
	rlm realm,
	executor address,
	group *pdca.Group,
	expectedAmountIn,
	amountOutMin,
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

	// The executor's fee comes out of the round input;
	// orders share the fee and the output in proportion to their input.
	executionFeeRate := config.ExecutionFeeRate()
	executionFeeAmount, err := pdca.CalculateExecutionFeeAmount(orderAmount, executionFeeRate)
	if err != nil {
		return groupRoundResult{}, err
	}

	swapAmountIn := gnsmath.SafeSubInt64(orderAmount, executionFeeAmount)

	selectedPool, err := selectRoundPool(group, swapAmountIn)
	if err != nil {
		return groupRoundResult{}, err
	}

	// Orders may join or leave between the keeper's quote and inclusion.
	// Keep the quoted minimum price instead of reverting the round.
	amountOutMin, err = pdca.ScaleAmountOutMin(amountOutMin, orderAmount, expectedAmountIn)
	if err != nil {
		return groupRoundResult{}, err
	}

	// Effects independent of the swap result.
	round := group.Round() + 1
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

	if err := d.store.SetExecuting(0, rlm, true); err != nil {
		return groupRoundResult{}, err
	}

	swapAmountOut, err := swapExactIn(0, rlm, group, selectedPool.fee, swapAmountIn, amountOutMin, currentTimestamp)
	if err != nil {
		return groupRoundResult{}, err
	}

	protocolFeeRate := config.ProtocolFeeRate()
	protocolFeeAmount, err := pdca.CalculateProtocolFeeAmount(swapAmountOut, protocolFeeRate)
	if err != nil {
		return groupRoundResult{}, makeErrorWithDetails(errInvalidProtocolFeeRate, err.Error())
	}

	executedAmountOut := gnsmath.SafeSubInt64(swapAmountOut, protocolFeeAmount)

	outputPerAmountX128, err := pdca.CalculateOutputPerAmountX128(executedAmountOut, orderAmount)
	if err != nil {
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

	// Fill the log CreateOrder allocated for this round, in place.
	group.RecordExecutionLog(round, pdca.ExecutionResult{
		ExecutionTimestamp: currentTimestamp,
		PoolFee:            selectedPool.fee,
		ExecutedAmountIn:   orderAmount,
		ExecutionFeeAmount: executionFeeAmount,
		SwapAmountOut:      swapAmountOut,
		ProtocolFeeAmount:  protocolFeeAmount,
		ExecutedAmountOut:  executedAmountOut,
	})

	if executionFeeAmount > 0 {
		common.SafeGRC20Transfer(0, rlm, group.InputToken(), executor, executionFeeAmount)
	}

	forwardedProtocolFeeAmount, pendingProtocolFeeAmount := d.collectProtocolFee(0, rlm, group.OutputToken(), protocolFeeAmount)

	if err := d.store.SetExecuting(0, rlm, false); err != nil {
		return groupRoundResult{}, err
	}

	return groupRoundResult{
		poolPath:                   selectedPool.poolPath,
		scheduledTimestamp:         scheduledTimestamp,
		executionTimestamp:         currentTimestamp,
		executedAmountIn:           orderAmount,
		executionFeeAmount:         executionFeeAmount,
		swapAmountIn:               swapAmountIn,
		swapAmountOut:              swapAmountOut,
		protocolFeeAmount:          protocolFeeAmount,
		executedAmountOut:          executedAmountOut,
		executionFeeRate:           executionFeeRate,
		protocolFeeRate:            protocolFeeRate,
		endedOrderAmount:           endedOrderAmount,
		forwardedProtocolFeeAmount: forwardedProtocolFeeAmount,
		pendingProtocolFeeAmount:   pendingProtocolFeeAmount,
	}, nil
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
