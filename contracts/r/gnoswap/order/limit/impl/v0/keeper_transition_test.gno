package impl

import (
	"testing"
	"time"

	manager "gno.land/p/gnoswap/order/access/manager/v0"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func TestLimitKeeperGrantRevokeRegrantSettlesOneFundedOrder(cur realm, t *testing.T) {
	unitPrepare(cur)

	keeperAddress := testutils.TestAddress("lim-trans-keeper")
	originalRole := keeper.GetTargetFunctionRole(keeper.LimitTarget, keeper.SelectorExecuteOrder)
	originalClosed := keeper.IsTargetClosed(keeper.LimitTarget)

	originalMembershipSince := keeper.GetRoleMemberSince(keeper.DCAKeeperRole, keeperAddress)
	defer unitRestoreKeeperTransitionPolicy(cur, originalRole, originalClosed, keeperAddress, originalMembershipSince)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, keeper.DCAKeeperRole)
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, false)
	uassert.True(t, keeper.GetTargetFunctionRole(keeper.LimitTarget, keeper.SelectorExecuteOrder) == keeper.DCAKeeperRole, "the Limit execute selector is reassigned to the DCA keeper role")
	uassert.True(t, !keeper.IsAuthorized(keeper.LimitTarget, keeper.SelectorExecuteOrder, keeperAddress), "ungranted account is denied by the reassigned selector")

	orderID := unitCreate(cur, unitAlice, 1_000, 500, time.Now().Unix()+3_600)
	defer unitCancelTransitionOrder(cur, orderID)

	ownerInputAfterCreate := foo.BalanceOf(unitAlice)
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	ownerOutputBefore := bar.BalanceOf(unitAlice)
	keeperInputBefore := foo.BalanceOf(keeperAddress)
	keeperOutputBefore := bar.BalanceOf(keeperAddress)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddress)
	uassert.True(t, keeper.HasRole(keeper.DCAKeeperRole, keeperAddress), "the granted keeper is an active role member")
	uassert.True(t, keeper.IsAuthorized(keeper.LimitTarget, keeper.SelectorExecuteOrder, keeperAddress), "the reassigned selector authorizes the granted keeper")

	testing.SetRealm(testing.NewUserRealm(keeperAddress))

	partialInput, partialOutput := lo.ExecuteOrder(cross(cur), orderID, 400, unitRoute, "100")
	unitLastPoolTime = time.Now().Unix()

	uassert.Equal(t, int64(400), partialInput)
	uassert.True(t, partialOutput > 0, "the grant permits a positive partial fill")

	partialOrder := lo.GetOrder(orderID)
	if partialOrder == nil {
		t.Fatalf("partially filled order was removed")
	}

	uassert.Equal(t, int64(400), partialOrder.FilledInput())
	uassert.Equal(t, int64(600), partialOrder.RemainingInput())
	uassert.Equal(t, ownerInputAfterCreate, foo.BalanceOf(unitAlice))
	uassert.Equal(t, ownerOutputBefore+partialOutput-partialOutput*feeRate/plimit.BpsDenominator, bar.BalanceOf(unitAlice))

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, keeperAddress)
	uassert.True(t, !keeper.HasRole(keeper.DCAKeeperRole, keeperAddress), "revocation removes keeper membership")

	beforeRejectedFill := unitReadSettlement(orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(keeperAddress))
	uassert.AbortsContains(t, cur, errNotKeeper, func() {
		lo.ExecuteOrder(cross(cur), orderID, 600, unitRoute, "100")
	})
	unitAssertSettlementUnchanged(t, beforeRejectedFill, orderID, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddress)
	uassert.True(t, keeper.HasRole(keeper.DCAKeeperRole, keeperAddress), "regrant restores keeper membership")

	testing.SetRealm(testing.NewUserRealm(keeperAddress))

	finalInput, finalOutput := lo.ExecuteOrder(cross(cur), orderID, 600, unitRoute, "100")
	unitLastPoolTime = time.Now().Unix()

	uassert.Equal(t, int64(600), finalInput)
	uassert.True(t, finalOutput > 0, "the regranted keeper completes the order")
	uassert.True(t, lo.GetOrder(orderID) == nil, "the completed order is removed")
	uassert.True(t, lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) == nil, "completion removes the owner's order index")
	uassert.Equal(t, ownerInputAfterCreate, foo.BalanceOf(unitAlice))

	totalOutput := partialOutput + finalOutput
	uassert.Equal(t, ownerOutputBefore+totalOutput-totalOutput*feeRate/plimit.BpsDenominator, bar.BalanceOf(unitAlice))
	uassert.Equal(t, keeperInputBefore, foo.BalanceOf(keeperAddress))
	uassert.Equal(t, keeperOutputBefore, bar.BalanceOf(keeperAddress))
}

func unitRestoreKeeperTransitionPolicy(cur realm, originalRole manager.RoleId, originalClosed bool, account address, originalMembershipSince int64) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrder, originalRole)
	keeper.SetTargetClosed(cross(cur), keeper.LimitTarget, originalClosed)

	if originalMembershipSince == 0 {
		keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, account)
	} else if keeper.GetRoleMemberSince(keeper.DCAKeeperRole, account) == 0 {
		keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, account)
	}
}

func unitCancelTransitionOrder(cur realm, orderID uint64) {
	if lo.GetOrder(orderID) == nil {
		return
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	lo.CancelOrder(cross(cur), orderID)
}
