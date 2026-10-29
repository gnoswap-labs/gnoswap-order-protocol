package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	_ "gno.land/r/gnoswap/common/v1"
)

func TestCreateOrderRejectsInvalidTokenTermsWithoutChangingStore(cur realm, t *testing.T) {
	owner := testutils.TestAddress("limit-create-owner")
	tests := []struct {
		name          string
		tokenIn       string
		tokenOut      string
		expectedError string
	}{
		{name: "empty input token", tokenOut: "out", expectedError: errInvalidTokenIn},
		{name: "empty output token", tokenIn: "in", expectedError: errInvalidTokenOut},
		{name: "same token", tokenIn: "same", tokenOut: "same", expectedError: errSameToken},
		{name: "unregistered input token", tokenIn: "gno.land/r/gnoswap/order/limit/testing/missing.LIMITTEST", tokenOut: "out", expectedError: errInvalidTokenIn},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			orderStore := newInitializedLimitOrderStore(cur)
			implementation := NewLimitOrderImpl(orderStore)

			testing.SetRealm(testing.NewUserRealm(owner))

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				createTestOrder(cross(cur), implementation, tt.tokenIn, tt.tokenOut, 10, 5, 0, time.Now().Unix()+3600)
			})

			if orderStore.GetNextOrderID() != 1 || orderStore.GetOrders().Get(plimit.OrderKey(1)) != nil || orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, 1)) != nil {
				t.Fatalf("rejected creation changed next ID or order indexes")
			}
		})
	}
}
