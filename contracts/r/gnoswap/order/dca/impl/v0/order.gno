package impl

import (
	"chain/runtime"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
)

// CreateOrder escrows the order input and the prepaid creation fee,
// and adds the order's per-round amount to its group.
// The order takes part in the group's next executionCount rounds only;
// the caller pays for the execution logs of rounds no order covered yet.
func (d *dcaOrderImpl) CreateOrder(
	_ int,
	rlm realm,
	inputToken string,
	outputToken string,
	interval int64,
	amountPerExecution int64,
	executionCount int64,
) uint64 {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	// Do not escrow funds that cannot be withdrawn.
	assertIsNotHalted(halt.OperationWithdraw)
	d.assertIsNotExecuting()

	prev := rlm.Previous()
	caller := prev.Address()
	access.AssertIsValidAddress(caller)

	config := d.store.GetConfig()
	assertIsValidPair(inputToken, outputToken)
	assertIsAllowedInterval(config, interval)
	assertIsValidOrderSize(config, amountPerExecution, executionCount)

	order, group, isNewGroup, depositAmount, err := d.createOrder(
		0, rlm, caller, inputToken, outputToken, interval, amountPerExecution, executionCount,
	)
	if err != nil {
		panic(err.Error())
	}

	if isNewGroup {
		emitGroupCreated(caller, prev.PkgPath(), group)
	}
	emitOrderCreated(caller, prev.PkgPath(), order, group, depositAmount)

	return order.ID()
}

// createOrder stores the order, joins or creates its group,
// and pulls the deposit from the owner.
func (d *dcaOrderImpl) createOrder(
	_ int,
	rlm realm,
	owner address,
	inputToken string,
	outputToken string,
	interval int64,
	amountPerExecution int64,
	executionCount int64,
) (*pdca.Order, *pdca.Group, bool, int64, error) {
	orderAmount := gnsmath.SafeMulInt64(amountPerExecution, executionCount)
	creationFeeAmount, err := pdca.CalculateCreationFeeAmount(orderAmount, d.store.GetConfig().CreationFeeRate())
	if err != nil {
		return nil, nil, false, 0, err
	}

	depositAmount := gnsmath.SafeAddInt64(orderAmount, creationFeeAmount)

	currentTimestamp := time.Now().Unix()
	groups := d.store.GetGroups()
	groupID := pdca.MakeGroupID(inputToken, outputToken, interval)

	var group *pdca.Group
	isNewGroup := false
	if value := groups.Get(groupID); value != nil {
		group = value.(*pdca.Group)
	} else {
		// A new group can run its first round immediately.
		group = pdca.NewGroup(groupID, inputToken, outputToken, interval, currentTimestamp)
		groups.Set(groupID, group)
		isNewGroup = true
	}

	// An idle group has no participants,
	// so its next round can run now instead of at a stale or future slot.
	nextExecutionTimestamp := group.NextExecutionTimestamp()
	if group.OrderAmount() == 0 {
		nextExecutionTimestamp = currentTimestamp
	}

	orderID := d.store.GetNextOrderID()
	if err := d.store.SetNextOrderID(0, rlm, orderID+1); err != nil {
		return nil, nil, false, 0, err
	}

	order := pdca.NewOrder(orderID, owner, group, amountPerExecution, executionCount, creationFeeAmount, currentTimestamp, runtime.ChainHeight())

	// Allocate the logs now, so the owner pays their storage deposit
	// instead of the keeper who later executes the rounds.
	group.AllocateExecutionLogs(order.EndRound())

	roundMark := group.GetOrCreateRoundMark(order.EndRound())
	roundMark.SetOrderAmount(gnsmath.SafeAddInt64(roundMark.OrderAmount(), amountPerExecution))
	roundMark.SetOrderCount(roundMark.OrderCount() + 1)

	groupOrderAmount := gnsmath.SafeAddInt64(group.OrderAmount(), amountPerExecution)
	if err := d.rescheduleGroup(group, groupOrderAmount, nextExecutionTimestamp); err != nil {
		return nil, nil, false, 0, err
	}
	group.SetActiveOrderCount(group.ActiveOrderCount() + 1)

	d.store.GetOrders().Set(pdca.OrderKey(orderID), order)
	d.store.GetOrdersByOwner().Set(pdca.OwnerOrderKey(owner, orderID), orderID)
	d.store.GetOrdersByGroup().Set(pdca.GroupOrderKey(groupID, orderID), orderID)

	if creationFeeAmount > 0 {
		pendingCreationFees := d.store.GetPendingCreationFees()
		pendingCreationFeeAmount := getPendingCreationFeeAmount(pendingCreationFees, inputToken)
		pendingCreationFees.Set(inputToken, gnsmath.SafeAddInt64(pendingCreationFeeAmount, creationFeeAmount))
	}

	// Pull funds last; a failure reverts every write above.
	common.SafeGRC20TransferFrom(0, rlm, inputToken, owner, rlm.Address(), depositAmount)

	return order, group, isNewGroup, depositAmount, nil
}

// CancelOrder pays accrued output, refunds the input of unexecuted rounds,
// and closes the order.
// If every round already executed, the order completes instead,
// with nothing to refund.
func (d *dcaOrderImpl) CancelOrder(_ int, rlm realm, orderID uint64) (int64, int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	assertIsNotHalted(halt.OperationWithdraw)
	d.assertIsNotExecuting()

	prev := rlm.Previous()
	caller := prev.Address()

	order, group, err := d.getOrderWithGroup(orderID)
	if err != nil {
		panic(err.Error())
	}
	assertIsOrderOwner(order, caller)
	assertIsActiveOrder(order)

	refundedAmount, claimedAmount, isCompleted, err := d.cancelOrder(0, rlm, order, group)
	if err != nil {
		panic(err.Error())
	}

	if isCompleted {
		// Every round already executed: a completion, not a cancellation.
		emitOrderClaimed(caller, prev.PkgPath(), order, group, claimedAmount)
	} else {
		emitOrderCancelled(caller, prev.PkgPath(), order, group, claimedAmount)
	}

	releaseExecutionLogs(caller, prev.PkgPath(), group)

	return refundedAmount, claimedAmount
}

// cancelOrder closes an active order and transfers its output and refund.
// It returns the refunded input, the output paid, and whether every round
// had already executed.
func (d *dcaOrderImpl) cancelOrder(_ int, rlm realm, order *pdca.Order, group *pdca.Group) (int64, int64, bool, error) {
	endAccumulatedX128, isLastRoundExecuted, err := getOrderEndAccumulatedOutputPerAmountX128(order, group)
	if err != nil {
		return 0, 0, false, err
	}

	claimedAmount, _, isFullyPaid, err := calculatePayoutAndDebt(order.AmountPerExecution(), endAccumulatedX128, order.DebtX128())
	if err != nil {
		return 0, 0, false, err
	}
	if !isFullyPaid {
		// Closing the order must pay everything accrued in one transfer.
		return 0, 0, false, makeErrorWithDetails(errClaimFirst, ufmt.Sprintf("orderId(%d)", order.ID()))
	}

	refundedAmount := int64(0)
	status := pdca.OrderStatusCompleted
	if !isLastRoundExecuted {
		remainingRoundCount := order.EndRound() - group.Round()
		refundedAmount = gnsmath.SafeMulInt64(order.AmountPerExecution(), int64(remainingRoundCount))
		status = pdca.OrderStatusCancelled
		order.SetCancelRound(group.Round())

		groupOrderAmount := gnsmath.SafeSubInt64(group.OrderAmount(), order.AmountPerExecution())
		if err := d.rescheduleGroup(group, groupOrderAmount, group.NextExecutionTimestamp()); err != nil {
			return 0, 0, false, err
		}

		roundMark := group.GetRoundMark(order.EndRound())
		if roundMark == nil {
			return 0, 0, false, makeErrorWithDetails(errInvalidState, ufmt.Sprintf("missing mark for round %d", order.EndRound()))
		}
		roundMark.SetOrderAmount(gnsmath.SafeSubInt64(roundMark.OrderAmount(), order.AmountPerExecution()))
	}

	order.SetDebtX128(endAccumulatedX128)
	order.SetClaimedAmount(u256.Zero().Add(order.ClaimedAmount(), u256.NewUint(uint64(claimedAmount))))
	order.SetRefundedAmount(refundedAmount)
	order.SetStatus(status)
	order.SetFinalizedTimestamp(time.Now().Unix())

	if err := d.finalizeOrder(order, group); err != nil {
		return 0, 0, false, err
	}

	if claimedAmount > 0 {
		common.SafeGRC20Transfer(0, rlm, group.OutputToken(), order.Owner(), claimedAmount)
	}

	if refundedAmount > 0 {
		common.SafeGRC20Transfer(0, rlm, group.InputToken(), order.Owner(), refundedAmount)
	}

	return refundedAmount, claimedAmount, isLastRoundExecuted, nil
}

// Claim pays the order's accrued output to its owner,
// and releases the group's executed logs.
// Anyone may call it; the freed storage deposit goes to the caller.
// The order completes once every round executed and all output is paid.
func (d *dcaOrderImpl) Claim(_ int, rlm realm, orderID uint64) int64 {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	assertIsNotHalted(halt.OperationWithdraw)
	d.assertIsNotExecuting()

	prev := rlm.Previous()

	order, group, err := d.getOrderWithGroup(orderID)
	if err != nil {
		panic(err.Error())
	}
	assertIsActiveOrder(order)

	claimedAmount, _, err := d.claimOrder(0, rlm, prev.Address(), prev.PkgPath(), order, group)
	if err != nil {
		panic(err.Error())
	}

	releaseExecutionLogs(prev.Address(), prev.PkgPath(), group)

	return claimedAmount
}

// claimOrder pays an active order's accrued output to its owner,
// completing the order once its last round ran and everything is paid.
// It returns the amount paid and whether anything was paid or completed.
func (d *dcaOrderImpl) claimOrder(
	_ int,
	rlm realm,
	prevAddr address,
	prevRealm string,
	order *pdca.Order,
	group *pdca.Group,
) (int64, bool, error) {
	endAccumulatedX128, isLastRoundExecuted, err := getOrderEndAccumulatedOutputPerAmountX128(order, group)
	if err != nil {
		return 0, false, err
	}

	claimedAmount, newDebtX128, isFullyPaid, err := calculatePayoutAndDebt(order.AmountPerExecution(), endAccumulatedX128, order.DebtX128())
	if err != nil {
		return 0, false, err
	}

	// Nothing to pay or finalize: skip writes and events,
	// so anyone calling Claim cannot spam the owner's event history.
	if claimedAmount == 0 && !isLastRoundExecuted {
		return 0, false, nil
	}

	order.SetDebtX128(newDebtX128)
	order.SetClaimedAmount(u256.Zero().Add(order.ClaimedAmount(), u256.NewUint(uint64(claimedAmount))))

	// Output above one transfer is paid over several claims,
	// so complete only when the last round ran and everything is paid.
	if isLastRoundExecuted && isFullyPaid {
		order.SetStatus(pdca.OrderStatusCompleted)
		order.SetFinalizedTimestamp(time.Now().Unix())
		if err := d.finalizeOrder(order, group); err != nil {
			return 0, false, err
		}
	}

	if claimedAmount > 0 {
		common.SafeGRC20Transfer(0, rlm, group.OutputToken(), order.Owner(), claimedAmount)
	}

	emitOrderClaimed(prevAddr, prevRealm, order, group, claimedAmount)

	return claimedAmount, true, nil
}

// releaseExecutionLogs releases the group's executed logs at once,
// or every log once no active order remains,
// so the freed storage deposit is refunded to the caller.
func releaseExecutionLogs(prevAddr address, prevRealm string, group *pdca.Group) int64 {
	releasedCount := int64(0)
	if group.ActiveOrderCount() == 0 {
		releasedCount = group.ReleaseAllExecutionLogs()
	} else {
		releasedCount = group.ReleaseExecutedLogs()
	}

	if releasedCount > 0 {
		emitExecutionLogsReleased(prevAddr, prevRealm, group, releasedCount)
	}

	return releasedCount
}

// finalizeOrder releases a completed or cancelled order from its group
// and deletes all of its stored data: the order record, its owner and
// group index entries, and its end-round mark once no order references it.
//
// Freeing the storage refunds its deposit to the transaction signer,
// which pays keepers that finalize orders through ClaimGroupOrders.
// The order's final state is kept in the emitted event, not in state.
func (d *dcaOrderImpl) finalizeOrder(order *pdca.Order, group *pdca.Group) error {
	if err := releaseRoundMark(group, order.EndRound()); err != nil {
		return err
	}
	group.SetActiveOrderCount(group.ActiveOrderCount() - 1)

	d.store.GetOrders().Remove(pdca.OrderKey(order.ID()))
	d.store.GetOrdersByOwner().Remove(pdca.OwnerOrderKey(order.Owner(), order.ID()))
	d.store.GetOrdersByGroup().Remove(pdca.GroupOrderKey(group.ID(), order.ID()))

	return nil
}
