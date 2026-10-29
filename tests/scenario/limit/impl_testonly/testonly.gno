package testv1

import (
	plimit "gno.land/p/gnoswap/order/limit/v0"
	lo "gno.land/r/gnoswap/order/limit"
	impl "gno.land/r/gnoswap/order/limit/impl/v0"
)

func init(cur realm) {
	lo.RegisterInitializer(cross(cur), func(_ int, _ realm, store plimit.ILimitOrderStore) plimit.ILimitOrder {
		return impl.NewLimitOrderImpl(store)
	})
}
