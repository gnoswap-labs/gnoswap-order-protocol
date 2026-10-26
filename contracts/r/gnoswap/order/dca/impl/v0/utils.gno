package impl

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	ufmt "gno.land/p/nt/ufmt/v0"
)

// settle wraps pdca.Settle, reporting a backwards accumulator
// as invalid state.
func settle(rate int64, endAccX128 *u256.Uint, debtX128 *u256.Uint) (int64, *u256.Uint, bool, error) {
	payout, newDebt, fullySettled, err := pdca.Settle(rate, endAccX128, debtX128)
	if err != nil {
		return 0, nil, false, makeErrorWithDetails(errInvalidState, err.Error())
	}

	return payout, newDebt, fullySettled, nil
}

// settlementAcc returns the accumulator an order settles against,
// and whether all of its rounds have executed.
func settlementAcc(order *pdca.Order, group *pdca.Group) (*u256.Uint, bool, error) {
	if group.Round() < order.EndRound() {
		return group.AccX128(), false, nil
	}

	mark := group.GetRoundMark(order.EndRound())
	if mark == nil || !mark.IsExecuted() {
		return nil, false, makeErrorWithDetails(errInvalidState, ufmt.Sprintf("missing snapshot for round %d", order.EndRound()))
	}

	return mark.AccX128(), true, nil
}

// executedRounds returns how many rounds the order took part in.
// A cancelled order stops counting at its cancellation round.
func executedRounds(order *pdca.Order, group *pdca.Group) uint64 {
	round := group.Round()
	if order.Status() == pdca.OrderStatusCancelled && order.CancelRound() < round {
		round = order.CancelRound()
	}

	if round > order.EndRound() {
		round = order.EndRound()
	}

	if round < order.StartRound() {
		return 0
	}

	return round - order.StartRound()
}

// releaseRoundMark drops one order reference from its end-round mark,
// removing the mark once no order references it.
func releaseRoundMark(group *pdca.Group, round uint64) error {
	mark := group.GetRoundMark(round)
	if mark == nil {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("missing mark for round %d", round))
	}

	refCount := mark.RefCount() - 1
	if refCount < 0 {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("negative refCount for round %d", round))
	}

	if refCount > 0 {
		mark.SetRefCount(refCount)
		return nil
	}

	if !mark.IsExecuted() && mark.EndingRate() != 0 {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("unexecuted mark %d still has ending rate", round))
	}

	group.RemoveRoundMark(round)

	return nil
}

func scheduleKey(group *pdca.Group) string {
	return pdca.ScheduleKey(group.NextExecutionAt(), group.ID())
}

// reschedule sets a group's rate and next execution time,
// keeping the schedule index in sync.
// Only groups with a positive rate are indexed.
func (d *dcaOrderImpl) reschedule(group *pdca.Group, rate int64, next int64) error {
	if rate < 0 {
		return makeErrorWithDetails(errInvalidState, ufmt.Sprintf("negative rate for group %s", group.ID()))
	}

	schedule := d.store.GetScheduledGroups()
	if group.Rate() > 0 {
		schedule.Remove(scheduleKey(group))
	}

	group.SetRate(rate)
	group.SetNextExecutionAt(next)

	if rate > 0 {
		schedule.Set(scheduleKey(group), group.ID())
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

func (d *dcaOrderImpl) pendingFee(tokenPath string) int64 {
	value := d.store.GetPendingFees().Get(tokenPath)
	if value == nil {
		return 0
	}

	return value.(int64)
}
