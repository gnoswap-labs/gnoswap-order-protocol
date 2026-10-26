package impl

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/halt"
)

// SettleGroup pays accrued output to the owners of a group's active orders,
// like Claim, so owners receive output without claiming.
// Anyone may call it; output always goes to the order owner.
//
// One call examines at most min(maxOrders, maxSettleBatch) orders after
// startAfterOrderID, in ID order, so its gas stays bounded.
// The returned cursor is the last examined order ID; pass it back until it
// is 0. New orders get higher IDs and finished orders leave the index,
// so changes between calls neither skip nor repeat an order.
func (d *dcaOrderImpl) SettleGroup(_ int, rlm realm, groupID string, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	assertIsNotHalted(halt.OperationWithdraw)
	d.assertIsNotExecuting()

	if maxOrders <= 0 {
		panic(makeErrorWithDetails(errInvalidAmount, ufmt.Sprintf("maxOrders(%d) must be positive", maxOrders)).Error())
	}

	group, err := d.getGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	prev := rlm.Previous()
	examined, settled, nextCursor, err := d.settleGroup(0, rlm, prev.Address(), prev.PkgPath(), group, startAfterOrderID, maxOrders)
	if err != nil {
		panic(err.Error())
	}

	emitGroupSettled(prev.Address(), prev.PkgPath(), groupID, examined, settled, nextCursor)

	return settled, nextCursor
}

// settleGroup claims one page of the group's orders. It returns the number
// of orders examined and settled, and the cursor for the next page.
func (d *dcaOrderImpl) settleGroup(
	_ int,
	rlm realm,
	prevAddr address,
	prevRealm string,
	group *pdca.Group,
	startAfterOrderID uint64,
	maxOrders int,
) (int, int, uint64, error) {
	limit := int64(maxOrders)
	if batch := d.store.GetConfig().MaxSettleBatch(); limit > batch {
		limit = batch
	}

	orderIDs, more := d.groupOrderIDs(group.ID(), startAfterOrderID, int(limit))

	settled := 0
	for _, orderID := range orderIDs {
		order, err := d.getOrder(orderID)
		if err != nil {
			return 0, 0, 0, err
		}

		_, touched, err := d.claimOrder(0, rlm, prevAddr, prevRealm, order, group)
		if err != nil {
			return 0, 0, 0, err
		}
		if touched {
			settled++
		}
	}

	nextCursor := uint64(0)
	if more {
		nextCursor = orderIDs[len(orderIDs)-1]
	}

	return len(orderIDs), settled, nextCursor, nil
}

// groupOrderIDs returns up to count active order IDs of a group after
// startAfterID, and whether more remain. IDs are collected before any
// order is settled, since settlement may remove entries from the index.
func (d *dcaOrderImpl) groupOrderIDs(groupID string, startAfterID uint64, count int) ([]uint64, bool) {
	if startAfterID == ^uint64(0) {
		return nil, false
	}

	prefix := pdca.GroupOrderPrefix(groupID)
	start := pdca.GroupOrderKey(groupID, startAfterID+1)

	ids := []uint64{}
	more := false
	d.store.GetOrdersByGroup().Iterate(start, pdca.PrefixEnd(prefix), func(_ string, value any) bool {
		if len(ids) == count {
			more = true
			return true
		}

		ids = append(ids, value.(uint64))
		return false
	})

	return ids, more
}
