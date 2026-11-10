package impl

import (
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/pool"
)

// Pool whitelist.
//
// Rounds trade only on whitelisted pools, and a new order needs at least one
// whitelisted pool for its pair. Admin and governance manage the whitelist,
// as do accounts holding the role gno.land/r/gnoswap/order/keeper assigns to
// each selector (DCAManagerRole at deployment).
// A pair also needs a price limit per direction before its orders can trade
// (see SetPairPriceLimit).
// Removing a pool does not touch existing orders: their rounds keep
// trading on the pair's other whitelisted pools, and revert while it has none.

// AddWhitelistedPool lets rounds trade on poolPath, an existing pool.
func (d *dcaOrderImpl) AddWhitelistedPool(_ int, rlm realm, poolPath string) {
	prev := d.assertIsManagerCall(0, rlm, keeper.SelectorAddWhitelistedPool)

	if !pool.ExistsPoolPath(poolPath) {
		panic(makeErrorWithDetails(errInvalidWhitelistedPool, ufmt.Sprintf("poolPath(%s) does not exist", poolPath)).Error())
	}

	whitelistedPools := d.store.GetWhitelistedPools()
	if whitelistedPools.Has(poolPath) {
		panic(makeErrorWithDetails(errInvalidWhitelistedPool, ufmt.Sprintf("poolPath(%s) is already whitelisted", poolPath)).Error())
	}

	whitelistedPools.Set(poolPath, true)

	emitWhitelistedPoolUpdated(prev.Address(), prev.PkgPath(), poolPath, true)
}

// RemoveWhitelistedPool stops rounds from trading on poolPath.
func (d *dcaOrderImpl) RemoveWhitelistedPool(_ int, rlm realm, poolPath string) {
	prev := d.assertIsManagerCall(0, rlm, keeper.SelectorRemoveWhitelistedPool)

	if _, removed := d.store.GetWhitelistedPools().Remove(poolPath); !removed {
		panic(makeErrorWithDetails(errInvalidWhitelistedPool, ufmt.Sprintf("poolPath(%s) is not whitelisted", poolPath)).Error())
	}

	emitWhitelistedPoolUpdated(prev.Address(), prev.PkgPath(), poolPath, false)
}
