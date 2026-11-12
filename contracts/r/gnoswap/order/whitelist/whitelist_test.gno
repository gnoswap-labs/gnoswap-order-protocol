package whitelist

import (
	"testing"

	"gno.land/p/gnoswap/gnsmath/v1"
	"gno.land/p/gnoswap/order/access/manager/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	bptree "gno.land/p/nt/bptree/v0"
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

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			whitelistedPools = bptree.NewBPTreeN(16)

			testing.SetRealm(testing.NewUserRealm(adminAddr))

			if tt.role != manager.AdminRole {
				keeper.GrantRole(cross(cur), tt.role, managerAddr)
			}

			testing.SetRealm(testing.NewUserRealm(managerAddr))

			if tt.allowed {
				AddWhitelistedPool(cross(cur), path)
				uassert.True(t, IsWhitelistedPool(path))
				RemoveWhitelistedPool(cross(cur), path)
				uassert.False(t, IsWhitelistedPool(path))
			} else {
				uassert.AbortsContains(t, cur, errUnauthorized, func() { AddWhitelistedPool(cross(cur), path) })
				uassert.False(t, IsWhitelistedPool(path))
				testing.SetRealm(testing.NewUserRealm(adminAddr))
				AddWhitelistedPool(cross(cur), path)
				testing.SetRealm(testing.NewUserRealm(managerAddr))
				uassert.AbortsContains(t, cur, errUnauthorized, func() { RemoveWhitelistedPool(cross(cur), path) })
				uassert.True(t, IsWhitelistedPool(path))
			}

			testing.SetRealm(testing.NewUserRealm(adminAddr))

			if tt.role != manager.AdminRole {
				keeper.RevokeRole(cross(cur), tt.role, managerAddr)
			}
		})
	}
}

func TestPoolValidationAndPairMembership(cur realm, t *testing.T) {
	path := ensurePool(cur, 500)
	otherPath := ensurePool(cur, 3000)
	whitelistedPools = bptree.NewBPTreeN(16)

	testing.SetRealm(testing.NewUserRealm(adminAddr))

	uassert.False(t, HasWhitelistedPool(fooPath, barPath))
	uassert.AbortsContains(t, cur, errInvalidPool, func() { AddWhitelistedPool(cross(cur), "missing") })
	AddWhitelistedPool(cross(cur), path)
	AddWhitelistedPool(cross(cur), otherPath)
	uassert.True(t, HasWhitelistedPool(fooPath, barPath))
	uassert.True(t, HasWhitelistedPool(barPath, fooPath))
	uassert.False(t, HasWhitelistedPool(fooPath, fooPath))
	uassert.False(t, HasWhitelistedPool(fooPath, "gno.land/r/onbloc/baz.BAZ"))
	uassert.AbortsContains(t, cur, errInvalidPool, func() { AddWhitelistedPool(cross(cur), path) })

	RemoveWhitelistedPool(cross(cur), path)
	uassert.False(t, IsWhitelistedPool(path))
	uassert.True(t, HasWhitelistedPool(fooPath, barPath))
	uassert.Equal(t, true, GetWhitelistedPools().Get(otherPath))
	uassert.AbortsContains(t, cur, errInvalidPool, func() { RemoveWhitelistedPool(cross(cur), path) })
	RemoveWhitelistedPool(cross(cur), otherPath)
	uassert.False(t, HasWhitelistedPool(fooPath, barPath))
}
