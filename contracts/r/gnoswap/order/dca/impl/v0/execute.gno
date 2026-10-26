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
	"gno.land/r/gnoswap/router"
)

// ExecuteGroup sells one round of a group through the router,
// deducts the execution fee from the output,
// and credits the rest to the group accumulator.
// Anyone may call it: the schedule and the swap result are checked on-chain,
// and a failed swap reverts so the round can be retried.
func (d *dcaOrderImpl) ExecuteGroup(_ int, rlm realm, groupID string, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	d.assertIsNotExecuting()

	if amountOutMin < 0 || expectedAmountIn < 0 {
		panic(makeErrorWithDetails(
			errInvalidAmount,
			ufmt.Sprintf("expectedAmountIn(%d) amountOutMin(%d)", expectedAmountIn, amountOutMin),
		).Error())
	}

	prev := rlm.Previous()

	group, err := d.getGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	result, err := d.executeRound(0, rlm, prev.Address(), group, expectedAmountIn, amountOutMin)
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

// roundResult describes one executed round.
type roundResult struct {
	scheduledAt  int64
	amountIn     int64
	executionFee int64
	amountOut    int64
	endedRate    int64
}

// executeRound runs the group's next round: it checks the schedule, picks
// the pool, swaps, credits the accumulator, and pays the executor's fee.
//
// Checks-effects-interactions:
// the round, schedule, and next orderAmount are written before the router
// call, and an execution lock blocks re-entry while the swap and the
// execution fee transfer run.
// Only the swap-dependent accumulator is written after the swap.
func (d *dcaOrderImpl) executeGroupRound(
	_ int,
	rlm realm,
	executor address,
	group *pdca.Group,
	expectedAmountIn int64,
	amountOutMin int64,
) (roundResult, error) {
	config := d.store.GetConfig()
	now := time.Now().Unix()

	amountIn := group.Rate()
	if amountIn <= 0 {
		return roundResult{}, makeErrorWithDetails(errGroupNotExecutable, ufmt.Sprintf("groupId(%s) has no active rate", group.ID()))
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
	executionFee, err := pdca.ExecutionFee(amountIn, config.ExecutionFeeBps())
	if err != nil {
		return roundResult{}, err
	}
	swapIn := amountIn - executionFee

	selected, err := selectRoundPool(config, group, swapIn)
	if err != nil {
		return groupRoundResult{}, err
	}

	selectedPool, err := selectRoundPool(group, orderAmount)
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

	// Move to the next slot without the ending rate,
	// at least the execution gap after now.
	// A group with no rate left drops out of the schedule index.
	minGap, err := pdca.ExecutionGap(group.Interval(), config.MinExecutionGapBps())
	if err != nil {
		return roundResult{}, err
	}
	next := pdca.NextExecutionSlot(scheduledAt, now, group.Interval(), minGap)
	if err := d.reschedule(group, gnsmath.SafeSubInt64(amountIn, endedRate), next); err != nil {
		return roundResult{}, err
	}

	if err := d.store.SetExecuting(0, rlm, true); err != nil {
		return roundResult{}, err
	}
	amountOut, err := swapExactIn(0, rlm, group, selected.fee, swapIn, amountOutMin, now)
	if err != nil {
		return roundResult{}, err
	}
	if err := d.store.SetExecuting(0, rlm, false); err != nil {
		return roundResult{}, err
	}

	swapAmountOut, err := swapExactIn(0, rlm, group, selectedPool.fee, orderAmount, amountOutMin, currentTimestamp)
	if err != nil {
		return groupRoundResult{}, err
	}

	executionFeeRate := d.store.GetConfig().ExecutionFeeRate()

	executionFeeAmount, err := pdca.CalculateExecutionFeeAmount(swapAmountOut, executionFeeRate)
	if err != nil {
		return groupRoundResult{}, err
	}

	executedAmountOut := gnsmath.SafeSubInt64(swapAmountOut, executionFeeAmount)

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

	forwardedExecutionFeeAmount, pendingExecutionFeeAmount := d.collectExecutionFee(0, rlm, group.OutputToken(), executionFeeAmount)

	if executionFee > 0 {
		common.SafeGRC20Transfer(0, rlm, group.TokenIn(), executor, executionFee)
	}

	return roundResult{
		scheduledAt:  scheduledAt,
		amountIn:     amountIn,
		executionFee: executionFee,
		amountOut:    amountOut,
		endedRate:    endedRate,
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
