package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/keeper"
)

func TestExecuteOrderRejectsExpiredAndInvalidInputWithoutChangingState(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		amountIn      int64
		expiresAt     int64
		expectedError string
	}{
		{name: "zero input", amountIn: 0, expiresAt: time.Now().Unix() + 3600, expectedError: errInvalidFillAmount},
		{name: "negative input", amountIn: -1, expiresAt: time.Now().Unix() + 3600, expectedError: errInvalidFillAmount},
		{name: "input exceeds remaining principal", amountIn: 21, expiresAt: time.Now().Unix() + 3600, expectedError: errInvalidFillAmount},
		{name: "expired order", amountIn: 1, expiresAt: 1, expectedError: errOrderExpired},
	}
	caller := testutils.TestAddress("limit-exec-caller")
	target := cur.PkgPath()
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, caller)
	// The unit crossing helper runs under the implementation package, not the proxy.
	keeper.SetTargetFunctionRole(cross(cur), target, "ExecuteOrder", keeper.LimitKeeperRole)

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			owner := testutils.TestAddress("limit-exec-owner")

			order, err := plimit.NewOrder(4, owner, "in", "out", 20, 1, 0, 0, 100, tt.expiresAt)
			if err != nil {
				t.Fatalf("NewOrder() error = %v", err)
			}

			orderStore.GetOrders().Set(plimit.OrderKey(4), order)
			orderStore.GetOrdersByOwner().Set(plimit.OwnerOrderKey(owner, 4), uint64(4))
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(caller))
			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				executeTestOrder(cross(cur), implementation, 4, tt.amountIn, "", "")
			})

			storedOrder, ok := orderStore.GetOrders().Get(plimit.OrderKey(4)).(*plimit.Order)
			if !ok || storedOrder.FilledInput() != 0 || storedOrder.RefundedInput() != 0 || storedOrder.RemainingInput() != 20 || storedOrder.GrossOutput() != 0 || storedOrder.ExecutionFee() != 0 {
				t.Fatalf("rejected execution changed stored order accounting")
			}

			ownerID, ok := orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, 4)).(uint64)
			if !ok || ownerID != 4 {
				t.Fatalf("rejected execution changed the owner index")
			}
		})
	}

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, caller)
}
