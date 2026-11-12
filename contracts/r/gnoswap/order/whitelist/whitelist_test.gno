package whitelist

import (
	"testing"

	"gno.land/p/gnoswap/gnsmath/v1"
	"gno.land/p/gnoswap/order/access/manager/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/onbloc/bar"
	_ "gno.land/r/onbloc/foo"
)

const (
	fooPath = "gno.land/r/onbloc/foo.FOO"
	barPath = "gno.land/r/onbloc/bar.BAR"
)

var (
	adminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	managerAddr = testutils.TestAddress("whitelist_manager")
)

func ensurePool(cur realm, fee uint32) string {
	path := pool.GetPoolPath(fooPath, barPath, fee)
	if !pool.ExistsPoolPath(path) {
		testing.SetRealm(testing.NewUserRealm(adminAddr))
		gns.Approve(cross(cur), access.MustGetAddress(prbac.ROLE_POOL.String()), pool.GetPoolCreationFee())
		pool.CreatePool(cross(cur), barPath, fooPath, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	}

	return path
}

func TestPoolManagementAuthorization(cur realm, t *testing.T) {
	path := ensurePool(cur, 500)
	tests := []struct {
		name    string
		role    manager.RoleId
		allowed bool
	}{
		{name: "whitelist manager", role: keeper.WhitelistManagerRole, allowed: true},
		{name: "dca keeper cannot manage pools", role: keeper.DCAKeeperRole},
		{name: "limit keeper cannot manage pools", role: keeper.LimitKeeperRole},
		{name: "unprivileged caller", role: manager.AdminRole},
	}

	for _, target := range []string{TargetDCA, TargetLimit} {
		for _, tt := range tests {
			t.Run(target+"/"+tt.name, func(cur realm, t *testing.T) {
				resetState()
				testing.SetRealm(testing.NewUserRealm(adminAddr))

				if tt.role != manager.AdminRole {
					keeper.GrantRole(cross(cur), tt.role, managerAddr)
				}

				testing.SetRealm(testing.NewUserRealm(managerAddr))

				if tt.allowed {
					AddWhitelistedPool(cross(cur), target, path)
					uassert.True(t, IsWhitelistedPool(target, path))
					RemoveWhitelistedPool(cross(cur), target, path)
					uassert.False(t, IsWhitelistedPool(target, path))
				} else {
					uassert.AbortsContains(t, cur, errUnauthorized, func() { AddWhitelistedPool(cross(cur), target, path) })
					uassert.False(t, IsWhitelistedPool(target, path))
					testing.SetRealm(testing.NewUserRealm(adminAddr))
					AddWhitelistedPool(cross(cur), target, path)
					testing.SetRealm(testing.NewUserRealm(managerAddr))
					uassert.AbortsContains(t, cur, errUnauthorized, func() { RemoveWhitelistedPool(cross(cur), target, path) })
					uassert.True(t, IsWhitelistedPool(target, path))
				}

				testing.SetRealm(testing.NewUserRealm(adminAddr))

				if tt.role != manager.AdminRole {
					keeper.RevokeRole(cross(cur), tt.role, managerAddr)
				}
			})
		}
	}
}

func TestPoolValidationAndPairMembership(cur realm, t *testing.T) {
	path := ensurePool(cur, 500)
	otherPath := ensurePool(cur, 3000)

	for _, target := range []string{TargetDCA, TargetLimit} {
		t.Run(target, func(cur realm, t *testing.T) {
			resetState()
			testing.SetRealm(testing.NewUserRealm(adminAddr))

			uassert.False(t, HasWhitelistedPool(target, fooPath, barPath))
			uassert.AbortsContains(t, cur, errInvalidPool, func() { AddWhitelistedPool(cross(cur), target, "missing") })
			AddWhitelistedPool(cross(cur), target, path)
			AddWhitelistedPool(cross(cur), target, otherPath)
			uassert.True(t, HasWhitelistedPool(target, fooPath, barPath))
			uassert.True(t, HasWhitelistedPool(target, barPath, fooPath))
			uassert.False(t, HasWhitelistedPool(target, fooPath, fooPath))
			uassert.False(t, HasWhitelistedPool(target, fooPath, "gno.land/r/onbloc/baz.BAZ"))
			uassert.AbortsContains(t, cur, errInvalidPool, func() { AddWhitelistedPool(cross(cur), target, path) })

			RemoveWhitelistedPool(cross(cur), target, path)
			uassert.False(t, IsWhitelistedPool(target, path))
			uassert.True(t, HasWhitelistedPool(target, fooPath, barPath))
			uassert.Equal(t, true, GetWhitelistedPools(target).Get(otherPath))
			uassert.AbortsContains(t, cur, errInvalidPool, func() { RemoveWhitelistedPool(cross(cur), target, path) })
			RemoveWhitelistedPool(cross(cur), target, otherPath)
			uassert.False(t, HasWhitelistedPool(target, fooPath, barPath))
		})
	}
}

func TestTargetWhitelistIsolation(cur realm, t *testing.T) {
	path := ensurePool(cur, 500)
	otherPath := ensurePool(cur, 3000)

	resetState()
	testing.SetRealm(testing.NewUserRealm(adminAddr))

	AddWhitelistedPool(cross(cur), TargetDCA, path)
	uassert.True(t, HasWhitelistedPool(TargetDCA, fooPath, barPath))
	uassert.False(t, HasWhitelistedPool(TargetLimit, fooPath, barPath))
	uassert.Equal(t, 0, GetWhitelistedPools(TargetLimit).Size())

	// The same pool can be listed independently, without a duplicate error.
	AddWhitelistedPool(cross(cur), TargetLimit, path)
	AddWhitelistedPool(cross(cur), TargetDCA, otherPath)
	uassert.Equal(t, 2, GetWhitelistedPools(TargetDCA).Size())
	uassert.Equal(t, 1, GetWhitelistedPools(TargetLimit).Size())
	uassert.True(t, GetWhitelistedPools(TargetLimit).Get(otherPath) == nil)
	uassert.AbortsContains(t, cur, errInvalidPool, func() { RemoveWhitelistedPool(cross(cur), TargetLimit, otherPath) })
	uassert.True(t, IsWhitelistedPool(TargetDCA, otherPath))

	RemoveWhitelistedPool(cross(cur), TargetDCA, path)
	uassert.False(t, IsWhitelistedPool(TargetDCA, path))
	uassert.True(t, IsWhitelistedPool(TargetLimit, path))
	RemoveWhitelistedPool(cross(cur), TargetLimit, path)
	uassert.False(t, HasWhitelistedPool(TargetLimit, fooPath, barPath))
	uassert.True(t, HasWhitelistedPool(TargetDCA, fooPath, barPath))
}

func TestInvalidTargetsAreRejected(cur realm, t *testing.T) {
	path := ensurePool(cur, 500)

	resetState()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddWhitelistedPool(cross(cur), TargetDCA, path)

	for _, target := range []string{"", "all", "DCA", "unknown"} {
		t.Run(target, func(cur realm, t *testing.T) {
			uassert.AbortsContains(t, cur, errInvalidTarget, func() { AddWhitelistedPool(cross(cur), target, path) })
			uassert.AbortsContains(t, cur, errInvalidTarget, func() { RemoveWhitelistedPool(cross(cur), target, path) })
			uassert.PanicsContains(t, cur, errInvalidTarget, func() { IsWhitelistedPool(target, path) })
			uassert.PanicsContains(t, cur, errInvalidTarget, func() { GetWhitelistedPools(target) })
			uassert.PanicsContains(t, cur, errInvalidTarget, func() { HasWhitelistedPool(target, fooPath, fooPath) })
			uassert.True(t, IsWhitelistedPool(TargetDCA, path))
			uassert.False(t, IsWhitelistedPool(TargetLimit, path))
		})
	}
}

func TestManagerAuthorizationRejectsRetainedRealm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(adminAddr))

	stale := cur
	uassert.AbortsContains(t, cur, "rlm does not match the current crossing frame", func() {
		func(cur realm) {
			assertIsManagerCall(0, stale, keeper.SelectorAddWhitelistedPool)
		}(cross(cur))
	})
}
