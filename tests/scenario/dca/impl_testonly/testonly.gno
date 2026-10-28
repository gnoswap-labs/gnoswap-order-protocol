// Package testonly is a TEST-ONLY DCA implementation for the upgrade
// scenario (tests/scenario/dca/dca_upgrade_filetest.gno). NEVER DEPLOY IT:
// it lives under tests/, is not part of contracts/, and adds an admin hook
// that sets the proxy's execution lock directly.
//
// It registers with the proxy like impl/v0 and delegates every call to the
// v0 logic over the same proxy-owned store, so an upgrade to it exercises
// version switching on live state without a second copy of the business
// logic.
//
// The hook: SetMaxClaimBatchSize(LockHook) / SetMaxClaimBatchSize(UnlockHook)
// (admin only) sets / clears the execution lock, so the scenario can check
// that UpgradeImpl and every entry point honor it. impl/v0 rejects those
// values (above the 500 cap), which also tells the two versions apart.
package testonly

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"

	"gno.land/r/gnoswap/access/v1"
	dca "gno.land/r/gnoswap/order/dca"
	implv0 "gno.land/r/gnoswap/order/dca/impl/v0"
)

const (
	LockHook   int64 = 900_001
	UnlockHook int64 = 900_002
)

type testOnlyImpl struct {
	pdca.IDCAOrder // v0 logic

	store pdca.IDCAOrderStore
}

func init(cur realm) {
	dca.RegisterInitializer(cross(cur), func(_ int, rlm realm, dcaStore pdca.IDCAOrderStore) pdca.IDCAOrder {
		// The store already holds v0 data; nothing to migrate.
		return &testOnlyImpl{IDCAOrder: implv0.NewDCAOrderImpl(dcaStore), store: dcaStore}
	})
}

// SetMaxClaimBatchSize delegates to v0 except for the lock test hooks.
func (v *testOnlyImpl) SetMaxClaimBatchSize(_ int, rlm realm, maxClaimBatchSize int64) {
	if maxClaimBatchSize != LockHook && maxClaimBatchSize != UnlockHook {
		v.IDCAOrder.SetMaxClaimBatchSize(0, rlm, maxClaimBatchSize)
		return
	}

	access.AssertIsRlmCurrent(0, rlm)
	access.AssertIsAdminOrGovernance(rlm.Previous().Address())

	if err := v.store.SetExecuting(0, rlm, maxClaimBatchSize == LockHook); err != nil {
		panic(err.Error())
	}
}
