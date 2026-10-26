package impl

import (
	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
)

func (l *limitOrderImpl) assertIsCall(_ int, rlm realm) realm {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	l.assertIsNotExecuting()
	return rlm.Previous()
}

func (l *limitOrderImpl) assertIsAdminCall(_ int, rlm realm) realm {
	prev := l.assertIsCall(0, rlm)
	access.AssertIsAdminOrGovernance(prev.Address())
	return prev
}

func (l *limitOrderImpl) assertIsNotExecuting() {
	if l.store.IsExecuting() {
		panic(makeErrorWithDetails(errReentrant, "order operation in progress").Error())
	}
}

func assertIsOrderOwner(order *plimit.Order, caller address) {
	if order.Owner() != caller {
		panic(makeErrorWithDetails(errNotOrderOwner, "order belongs to another caller").Error())
	}
}

func (l *limitOrderImpl) lock(_ int, rlm realm) {
	l.assertIsNotExecuting()
	if err := l.store.SetExecuting(0, rlm, true); err != nil {
		panic(err.Error())
	}
}

func (l *limitOrderImpl) unlock(_ int, rlm realm) {
	if err := l.store.SetExecuting(0, rlm, false); err != nil {
		panic(err.Error())
	}
}
