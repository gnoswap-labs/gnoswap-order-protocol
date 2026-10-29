package impl

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func TestLimitTreeTraversalReturnsDetachedOrders(cur realm, t *testing.T) {
	for _, method := range []string{"GetByIndex", "Iterate", "ReverseIterate", "IterateByOffset", "ReverseIterateByOffset"} {
		t.Run(method, func(cur realm, t *testing.T) {
			s := newInitializedLimitOrderStore(cur)
			stored, err := plimit.NewOrder(7, unitAlice, unitFooPath, unitBarPath, 1000, 500, 0, 15, 100, 200)
			urequire.NoError(t, err)
			s.GetOrders().Set(plimit.OrderKey(7), stored)
			implementation := NewLimitOrderImpl(s)
			tree := implementation.GetOrders()

			var exposed *plimit.Order

			visit := func(_ string, value any) bool {
				exposed = value.(*plimit.Order)
				return true
			}

			switch method {
			case "GetByIndex":
				_, value := tree.GetByIndex(0)
				exposed = value.(*plimit.Order)
			case "Iterate":
				tree.Iterate("", "", visit)
			case "ReverseIterate":
				tree.ReverseIterate("", "", visit)
			case "IterateByOffset":
				tree.IterateByOffset(0, 1, visit)
			case "ReverseIterateByOffset":
				tree.ReverseIterateByOffset(0, 1, visit)
			}

			urequire.NotNil(t, exposed)
			uassert.Equal(t, int64(1000), exposed.RefundInput())
			uassert.Equal(t, int64(0), implementation.GetOrder(7).RefundedInput())
			uassert.Equal(t, int64(1000), implementation.GetOrder(7).RemainingInput())
		})
	}
}

func TestLimitGetConfigCannotChangePolicy(cur realm, t *testing.T) {
	s := newInitializedLimitOrderStore(cur)
	s.GetConfig().SetMinMakingAmount(321)
	s.GetConfig().SetDustThreshold(37)
	urequire.NoError(t, s.GetConfig().SetExecutionFeeRate(23))
	implementation := NewLimitOrderImpl(s)
	exposed := implementation.GetConfig()
	exposed.SetMinMakingAmount(1)
	exposed.SetDustThreshold(0)
	urequire.NoError(t, exposed.SetExecutionFeeRate(1000))
	uassert.Equal(t, int64(321), implementation.GetConfig().MinMakingAmount())
	uassert.Equal(t, int64(37), implementation.GetConfig().DustThreshold())
	uassert.Equal(t, int64(23), implementation.GetConfig().ExecutionFeeRate())
}
