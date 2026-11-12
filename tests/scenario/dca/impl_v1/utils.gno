package impl

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	ufmt "gno.land/p/nt/ufmt/v0"
)

// calculatePayout wraps pdca.CalculatePayout,
// reporting a backwards accumulator as invalid state.
func calculatePayout(amountPerExecution int64, endAccumulatedX128 *u256.Uint, debtX128 *u256.Uint) (int64, error) {
	payoutAmount, err := pdca.CalculatePayout(amountPerExecution, endAccumulatedX128, debtX128)
	if err != nil {
		return 0, makeErrorWithDetails(errInvalidState, err.Error())
	}

	return payoutAmount, nil
}

// calculateDebtX128AfterPayout wraps pdca.CalculateDebtX128AfterPayout,
// reporting an invalid payout as invalid state.
func calculateDebtX128AfterPayout(amountPerExecution int64, debtX128 *u256.Uint, payoutAmount int64) (*u256.Uint, error) {
	nextDebtX128, err := pdca.CalculateDebtX128AfterPayout(amountPerExecution, debtX128, payoutAmount)
	if err != nil {
		return nil, makeErrorWithDetails(errInvalidState, err.Error())
	}

	return nextDebtX128, nil
}

// getOrderEndAccumulatedOutputPerAmountX128 returns the accumulator an order
// is paid against, and whether all of its rounds have executed.
func getOrderEndAccumulatedOutputPerAmountX128(order *pdca.Order, group *pdca.Group) (*u256.Uint, bool, error) {
	if group.Round() < order.EndRound() {
		return group.AccumulatedOutputPerAmountX128(), false, nil
	}

	roundMark := group.GetRoundMark(order.EndRound())
	if roundMark == nil {
		return nil, false, makeErrorWithDetails(errInvalidState, ufmt.Sprintf("missing snapshot for round %d", order.EndRound()))
	}

	return roundMark.AccumulatedOutputPerAmountX128(), true, nil
}

// releaseRoundMark drops one order reference from its end-round mark,
// removing the mark once no order references it.
func releaseRoundMark(group *pdca.Group, round uint64) error {
	roundMark := group.GetRoundMark(round)
	if roundMark == nil {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("missing mark for round %d", round))
	}

	orderCount := roundMark.OrderCount() - 1
	if orderCount < 0 {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("negative order count for round %d", round))
	}

	if orderCount > 0 {
		roundMark.SetOrderCount(orderCount)
		return nil
	}

	if round > group.Round() && roundMark.OrderAmount() != 0 {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("unexecuted mark %d still has order amount", round))
	}

	group.RemoveRoundMark(round)

	return nil
}

// getMinAmountPerExecution returns the smallest amountPerExecution of the
// group's orders that sell in round, or false when none does.
// The amount index keeps finished orders until they are paid out;
// with prune, the entries of orders whose last round is before round
// are removed on the way, as no later round sells them.
func (d *dcaOrderImpl) getMinAmountPerExecution(group *pdca.Group, round uint64, prune bool) (int64, bool) {
	orderAmountsByGroup := d.store.GetOrderAmountsByGroup()
	prefix := pdca.GroupOrderPrefix(group.ID())

	minAmountPerExecution := int64(0)
	found := false
	finishedKeys := []string{}

	orderAmountsByGroup.Iterate(prefix, pdca.PrefixEnd(prefix), func(key string, value any) bool {
		if value.(uint64) < round {
			if prune {
				finishedKeys = append(finishedKeys, key)
			}

			return false
		}

		minAmountPerExecution = pdca.GroupOrderAmountKeyAmount(group.ID(), key)
		found = true

		return true
	})

	for _, key := range finishedKeys {
		orderAmountsByGroup.Remove(key)
	}

	return minAmountPerExecution, found
}

func getScheduleKey(group *pdca.Group) string {
	return pdca.ScheduleKey(group.NextExecutionTimestamp(), group.ID())
}

// rescheduleGroup sets a group's order amount and next execution timestamp,
// keeping the schedule index in sync.
// Only groups with a positive order amount are indexed.
func (d *dcaOrderImpl) rescheduleGroup(group *pdca.Group, orderAmount int64, nextExecutionTimestamp int64) error {
	if orderAmount < 0 {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("negative order amount for group %s", group.ID()))
	}

	scheduledGroups := d.store.GetScheduledGroups()
	if group.OrderAmount() > 0 {
		scheduledGroups.Remove(getScheduleKey(group))
	}

	group.SetOrderAmount(orderAmount)
	group.SetNextExecutionTimestamp(nextExecutionTimestamp)

	if orderAmount > 0 {
		scheduledGroups.Set(getScheduleKey(group), group.ID())
	}

	return nil
}

func (d *dcaOrderImpl) getOrder(orderID uint64) (*pdca.Order, error) {
	value := d.store.GetOrders().Get(pdca.OrderKey(orderID))
	if value == nil {
		return nil, makeErrorWithDetails(errOrderNotFound, ufmt.Sprintf("orderId(%d)", orderID))
	}

	return value.(*pdca.Order), nil
}

func (d *dcaOrderImpl) getGroup(groupID string) (*pdca.Group, error) {
	value := d.store.GetGroups().Get(groupID)
	if value == nil {
		return nil, makeErrorWithDetails(errGroupNotFound, ufmt.Sprintf("groupId(%s)", groupID))
	}

	return value.(*pdca.Group), nil
}

// getOrderWithGroup returns an order and the group it belongs to.
func (d *dcaOrderImpl) getOrderWithGroup(orderID uint64) (*pdca.Order, *pdca.Group, error) {
	order, err := d.getOrder(orderID)
	if err != nil {
		return nil, nil, err
	}

	group, err := d.getGroup(order.GroupID())
	if err != nil {
		return nil, nil, err
	}

	return order, group, nil
}

// validateOrderOutput checks that the round credits an order of
// minAmountPerExecution, the smallest of the round, at least
// minOrderAmountOut of output, computed as its payout is: an order's payout
// only grows with amountPerExecution, so every order of the round then
// receives that much.
func validateOrderOutput(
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
