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
// The order takes part in the group's next totalExecutions rounds only.
func (d *dcaOrderImpl) CreateOrder(
	_ int,
	rlm realm,
	tokenIn string,
	tokenOut string,
	interval int64,
	amountPerExecution int64,
	totalExecutions int64,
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
	assertIsValidPair(tokenIn, tokenOut)
	assertIsAllowedInterval(config, interval)
	assertIsValidOrderSize(config, amountPerExecution, totalExecutions)

	order, group, isNewGroup, depositAmount, err := d.createOrder(
		0, rlm, caller, tokenIn, tokenOut, interval, amountPerExecution, totalExecutions,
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
	tokenIn string,
	tokenOut string,
	interval int64,
	amountPerExecution int64,
	totalExecutions int64,
) (*pdca.Order, *pdca.Group, bool, int64, error) {
	totalAmount := gnsmath.SafeMulInt64(amountPerExecution, totalExecutions)
	feeAmount, err := pdca.CreationFee(totalAmount, d.store.GetConfig().CreationFeeBps())
	if err != nil {
		return nil, nil, false, 0, err
	}
	depositAmount := gnsmath.SafeAddInt64(totalAmount, feeAmount)

	now := time.Now().Unix()
	groups := d.store.GetGroups()
	groupID := pdca.MakeGroupID(tokenIn, tokenOut, interval)

	var group *pdca.Group
	isNewGroup := false
	if value := groups.Get(groupID); value != nil {
		group = value.(*pdca.Group)
	} else {
		// A new group can run its first round immediately.
		group = pdca.NewGroup(groupID, tokenIn, tokenOut, interval, now)
		groups.Set(groupID, group)
		isNewGroup = true
	}

	// An idle group has no participants,
	// so its next round can run now instead of at a stale or future slot.
	next := group.NextExecutionAt()
	if group.Rate() == 0 {
		next = now
	}

	orderID := d.store.GetNextOrderID()
	if err := d.store.SetNextOrderID(0, rlm, orderID+1); err != nil {
		return nil, nil, false, 0, err
	}

	order := pdca.NewOrder(orderID, owner, group, amountPerExecution, totalExecutions, feeAmount, now, runtime.ChainHeight())

	mark := group.GetOrCreateRoundMark(order.EndRound())
	mark.SetEndingRate(gnsmath.SafeAddInt64(mark.EndingRate(), amountPerExecution))
	mark.SetRefCount(mark.RefCount() + 1)

	if err := d.reschedule(group, gnsmath.SafeAddInt64(group.Rate(), amountPerExecution), next); err != nil {
		return nil, nil, false, 0, err
	}
	group.SetActiveOrders(group.ActiveOrders() + 1)

	d.store.GetOrders().Set(pdca.OrderKey(orderID), order)
	d.store.GetOrdersByOwner().Set(pdca.OwnerOrderKey(owner, orderID), orderID)
	d.store.GetOrdersByGroup().Set(pdca.GroupOrderKey(groupID, orderID), orderID)

	if feeAmount > 0 {
		d.store.GetPendingFees().Set(tokenIn, gnsmath.SafeAddInt64(d.pendingFee(tokenIn), feeAmount))
	}

	// Pull funds last; a failure reverts every write above.
	common.SafeGRC20TransferFrom(0, rlm, tokenIn, owner, rlm.Address(), depositAmount)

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

	refund, claimed, finished, err := d.cancelOrder(0, rlm, order, group)
	if err != nil {
		panic(err.Error())
	}

	if finished {
		// Every round already executed: a completion, not a cancellation.
		emitOrderClaimed(caller, prev.PkgPath(), order, group, claimed)
	} else {
		emitOrderCancelled(caller, prev.PkgPath(), order, group, claimed)
	}

	return refund, claimed
}

// cancelOrder closes an active order and transfers its output and refund.
// It returns the refund, the output paid, and whether every round
// had already executed.
func (d *dcaOrderImpl) cancelOrder(_ int, rlm realm, order *pdca.Order, group *pdca.Group) (int64, int64, bool, error) {
	endAcc, finished, err := settlementAcc(order, group)
	if err != nil {
		return 0, 0, false, err
	}

	claimed, _, fullySettled, err := settle(order.AmountPerExecution(), endAcc, order.AccDebtX128())
	if err != nil {
		return 0, 0, false, err
	}
	if !fullySettled {
		// Closing the order must pay everything accrued in one transfer.
		return 0, 0, false, makeErrorWithDetails(errClaimFirst, ufmt.Sprintf("orderId(%d)", order.ID()))
	}

	refund := int64(0)
	status := pdca.OrderStatusCompleted
	if !finished {
		remainingRounds := order.EndRound() - group.Round()
		refund = gnsmath.SafeMulInt64(order.AmountPerExecution(), int64(remainingRounds))
		status = pdca.OrderStatusCancelled
		order.SetCancelRound(group.Round())

		rate := gnsmath.SafeSubInt64(group.Rate(), order.AmountPerExecution())
		if err := d.reschedule(group, rate, group.NextExecutionAt()); err != nil {
			return 0, 0, false, err
		}

		mark := group.GetRoundMark(order.EndRound())
		if mark == nil {
			return 0, 0, false, makeErrorWithDetails(errInvalidState, ufmt.Sprintf("missing mark for round %d", order.EndRound()))
		}
		mark.SetEndingRate(gnsmath.SafeSubInt64(mark.EndingRate(), order.AmountPerExecution()))
	}

	order.SetAccDebtX128(endAcc)
	order.SetClaimedOut(u256.Zero().Add(order.ClaimedOut(), u256.NewUint(uint64(claimed))))
	order.SetRefundedIn(refund)
	order.SetStatus(status)
	order.SetFinalizedAt(time.Now().Unix())

	if err := d.finalizeOrder(order, group); err != nil {
		return 0, 0, false, err
	}

	if claimed > 0 {
		common.SafeGRC20Transfer(0, rlm, group.TokenOut(), order.Owner(), claimed)
	}

	if refund > 0 {
		common.SafeGRC20Transfer(0, rlm, group.TokenIn(), order.Owner(), refund)
	}

	return refund, claimed, finished, nil
}

// Claim pays the order's accrued output to its owner.
// Anyone may call it.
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

	claimed, _, err := d.claimOrder(0, rlm, prev.Address(), prev.PkgPath(), order, group)
	if err != nil {
		panic(err.Error())
	}

	return claimed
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
	endAcc, finished, err := settlementAcc(order, group)
	if err != nil {
		return 0, false, err
	}

	claimed, newDebt, fullySettled, err := settle(order.AmountPerExecution(), endAcc, order.AccDebtX128())
	if err != nil {
		return 0, false, err
	}

	// Nothing to pay or finalize: skip writes and events,
	// so anyone calling Claim cannot spam the owner's event history.
	if claimed == 0 && !finished {
		return 0, false, nil
	}

	order.SetAccDebtX128(newDebt)
	order.SetClaimedOut(u256.Zero().Add(order.ClaimedOut(), u256.NewUint(uint64(claimed))))

	// Output above one transfer is paid over several claims,
	// so complete only when the last round ran and everything is paid.
	if finished && fullySettled {
		order.SetStatus(pdca.OrderStatusCompleted)
		order.SetFinalizedAt(time.Now().Unix())
		if err := d.finalizeOrder(order, group); err != nil {
			return 0, false, err
		}
	}

	if claimed > 0 {
		common.SafeGRC20Transfer(0, rlm, group.TokenOut(), order.Owner(), claimed)
	}

	emitOrderClaimed(prevAddr, prevRealm, order, group, claimed)

	return claimed, true, nil
}

// finalizeOrder releases a completed or cancelled order from its group
// and deletes all of its stored data: the order record, its owner and group
// index entries, and its end-round mark once no order references it.
//
// Freeing the storage refunds its deposit to the transaction signer,
// which pays keepers that finalize orders through SettleGroup.
// The order's final state is kept in the emitted event, not in state.
func (d *dcaOrderImpl) finalizeOrder(order *pdca.Order, group *pdca.Group) error {
	if err := releaseRoundMark(group, order.EndRound()); err != nil {
		return err
	}
	group.SetActiveOrders(group.ActiveOrders() - 1)

	d.store.GetOrders().Remove(pdca.OrderKey(order.ID()))
	d.store.GetOrdersByOwner().Remove(pdca.OwnerOrderKey(order.Owner(), order.ID()))
	d.store.GetOrdersByGroup().Remove(pdca.GroupOrderKey(group.ID(), order.ID()))

	return nil
}
