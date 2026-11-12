package whitelist

import (
	"chain"

	"gno.land/p/gnoswap/order/access/manager/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/p/gnoswap/utils/v1"
	rotree "gno.land/p/nt/bptree/rotree/v0"
	bptree "gno.land/p/nt/bptree/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/pool"
)

var whitelistedPools = bptree.NewBPTreeN(16)

const (
	errUnauthorized = "[GNOSWAP-ORDER-WHITELIST-001] unauthorized caller"
	errInvalidPool  = "[GNOSWAP-ORDER-WHITELIST-002] invalid whitelisted pool"
)

// AddWhitelistedPool permits DCA and limit orders to trade on an existing pool.
// Admin, governance, or the role assigned to this selector may call it.
func AddWhitelistedPool(cur realm, poolPath string) {
	prev := assertIsManagerCall(0, cur, keeper.SelectorAddWhitelistedPool)

	if !pool.ExistsPoolPath(poolPath) {
		panic(ufmt.Sprintf("%s || poolPath(%s) does not exist", errInvalidPool, poolPath))
	}

	if whitelistedPools.Has(poolPath) {
		panic(ufmt.Sprintf("%s || poolPath(%s) is already whitelisted", errInvalidPool, poolPath))
	}

	whitelistedPools.Set(poolPath, true)
	emitPoolUpdated(0, prev, poolPath, true)
}

// RemoveWhitelistedPool prevents new orders and fills from using this pool.
// Existing orders remain cancellable. Authorization matches AddWhitelistedPool.
func RemoveWhitelistedPool(cur realm, poolPath string) {
	prev := assertIsManagerCall(0, cur, keeper.SelectorRemoveWhitelistedPool)

	if _, removed := whitelistedPools.Remove(poolPath); !removed {
		panic(ufmt.Sprintf("%s || poolPath(%s) is not whitelisted", errInvalidPool, poolPath))
	}

	emitPoolUpdated(0, prev, poolPath, false)
}

func IsWhitelistedPool(poolPath string) bool {
	return whitelistedPools.Has(poolPath)
}

// GetWhitelistedPools returns a read-only poolPath -> true tree in key order.
func GetWhitelistedPools() *rotree.ReadOnlyTree {
	return rotree.Wrap(whitelistedPools, nil)
}

// HasWhitelistedPool reports whether the pair has an allowed existing direct pool.
func HasWhitelistedPool(tokenIn, tokenOut string) bool {
	if tokenIn == tokenOut {
		return false
	}

	for fee := range pool.GetFeeAmountTickSpacings() {
		poolPath := pool.GetPoolPath(tokenIn, tokenOut, uint32(fee))
		if IsWhitelistedPool(poolPath) && pool.ExistsPoolPath(poolPath) {
			return true
		}
	}

	return false
}

func assertIsManagerCall(_ int, rlm realm, selector manager.Selector) realm {
	common.AssertIsNotHandleNativeCoin()

	prev := rlm.Previous()
	caller := prev.Address()

	if access.IsAuthorized(prbac.ROLE_ADMIN.String(), caller) || access.IsAuthorized(prbac.ROLE_GOVERNANCE.String(), caller) || keeper.IsAuthorized(rlm.PkgPath(), selector, caller) {
		return prev
	}

	panic(ufmt.Sprintf("%s || caller(%s) selector(%s)", errUnauthorized, caller.String(), string(selector)))
}

func emitPoolUpdated(_ int, prev realm, poolPath string, whitelisted bool) {
	chain.Emit(
		"OrderWhitelistedPoolUpdated",
		"prevAddr", prev.Address().String(),
		"prevRealm", prev.PkgPath(),
		"poolPath", poolPath,
		"whitelisted", utils.FormatBool(whitelisted),
	)
}
