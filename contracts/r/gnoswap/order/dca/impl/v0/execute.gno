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
// and credits the output to the group accumulator.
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

	result, err := d.executeRound(0, rlm, prev.Address(), group, expectedAmountIn, amountOutMin)
	if err != nil {
		panic(err.Error())
	}

	emitGroupExecuted(prev.Address(), prev.PkgPath(), group, result)

	return result.amountIn, result.amountOut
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
// the round, schedule, and next rate are written before the router call,
// and an execution lock blocks re-entry while the swap runs.
// Only the swap-dependent accumulator is written afterwards.
func (d *dcaOrderImpl) executeRound(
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
	scheduledAt := group.NextExecutionAt()
	if now < scheduledAt {
		return roundResult{}, makeErrorWithDetails(
			errGroupNotExecutable,
			ufmt.Sprintf("groupId(%s) next execution at %d, now %d", group.ID(), scheduledAt, now),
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
		return roundResult{}, err
	}

	// Orders may join or leave between the keeper's quote and inclusion.
	// Keep the quoted minimum price instead of reverting the round.
	amountOutMin, err = pdca.ScaleAmountOutMin(amountOutMin, amountIn, expectedAmountIn)
	if err != nil {
		return roundResult{}, err
	}

	// Effects independent of the swap result.
	round := group.Round() + 1
	group.SetRound(round)
	group.SetLastExecutedAt(now)
	group.SetLastPoolPath(selected.poolPath)

	// Orders ending at this round stop selling from the next round.
	mark := group.GetRoundMark(round)
	endedRate := int64(0)
	if mark != nil {
		endedRate = mark.EndingRate()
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

	accDelta, err := pdca.AccumulatorDelta(amountOut, amountIn)
	if err != nil {
		return roundResult{}, err
	}
	newAcc, overflow := u256.Zero().AddOverflow(group.AccX128(), accDelta)
	if overflow {
		return roundResult{}, makeErrorWithDetails(errOverflow, "accumulator overflow")
	}

	group.SetAccX128(newAcc)
	if mark != nil {
		mark.SnapshotAccX128(newAcc)
	}

	// 256-bit statistics counters never overflow, so never block execution.
	group.SetTotalAmountIn(u256.Zero().Add(group.TotalAmountIn(), u256.NewUint(uint64(amountIn))))
	group.SetTotalAmountOut(u256.Zero().Add(group.TotalAmountOut(), u256.NewUint(uint64(amountOut))))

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
func swapExactIn(_ int, rlm realm, group *pdca.Group, fee uint32, amountIn int64, amountOutMin int64, now int64) (int64, error) {
	self := rlm.Address()
	tokenIn := group.TokenIn()
	tokenOut := group.TokenOut()
	route := tokenIn + ":" + tokenOut + ":" + utils.FormatUint(uint64(fee))

	routerAddr := access.MustGetAddress(prbac.ROLE_ROUTER.String())

	inBefore := common.BalanceOf(tokenIn, self)
	outBefore := common.BalanceOf(tokenOut, self)

	common.SafeGRC20Approve(0, rlm, tokenIn, routerAddr, amountIn)

	resultIn, resultOut := router.ExactInSingleSwapRoute(
		cross(rlm),
		tokenIn,
		tokenOut,
		utils.FormatInt(amountIn),
		route,
		utils.FormatInt(amountOutMin), // checked by the router after its fee
		"0",                           // no price limit: full input must be used
		now,
		"",
	)

	// Never leave a router allowance on escrowed funds.
	common.SafeGRC20Approve(0, rlm, tokenIn, routerAddr, 0)

	spent := inBefore - common.BalanceOf(tokenIn, self)
	received := common.BalanceOf(tokenOut, self) - outBefore

	if spent != amountIn || utils.SafeParseInt64(resultIn) != amountIn {
		return 0, makeErrorWithDetails(
			errSwapMismatch,
			ufmt.Sprintf("input spent(%d) router(%s) expected(%d)", spent, resultIn, amountIn),
		)
	}

	if received < 0 || utils.SafeParseInt64(resultOut) != received {
		return 0, makeErrorWithDetails(
			errSwapMismatch,
			ufmt.Sprintf("output received(%d) router(%s)", received, resultOut),
		)
	}

	return received, nil
}
