// PKGPATH: gno.land/r/gnoswap/order/dca
// Closing a target rejects every caller; reopening restores the existing policy.
package dca

import (
	"testing"

	"gno.land/p/gnoswap/order/access/manager/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	_ "gno.land/r/gnoswap/rbac/v1" // registers the admin role
)

var (
	adminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	keeperAddr  = testutils.TestAddress("keeper")
	limitAddr   = testutils.TestAddress("limit_keeper")
	malloryAddr = testutils.TestAddress("mallory")
)

// ExecuteGroup stands in for the order realm entrypoint guarded by the keeper.
func ExecuteGroup(cur realm) {
	keeper.AssertIsAuthorizedCaller(0, cur, keeper.SelectorExecuteGroup)
}

// call runs ExecuteGroup as caller and reports the authorization outcome.
func call(cur realm, name string, caller address) {
	testing.SetRealm(testing.NewUserRealm(caller))

	if r := revive(func() { ExecuteGroup(cross(cur)) }); r != nil {
		println(name + ": rejected")
		return
	}

	println(name + ": authorized")
}

func main(cur realm) {
	// ExecuteGroup on the DCA target is DCAKeeperRole at deployment;
	// make it public to show that closing overrides even PublicRole.
	call(cur, "no role at deployment", malloryAddr)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	call(cur, "public before close", malloryAddr)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.SetTargetClosed(cross(cur), keeper.DCATarget, true)
	call(cur, "public while closed", malloryAddr)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	call(cur, "dca keeper while closed", keeperAddr)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.SetTargetClosed(cross(cur), keeper.DCATarget, false)
	call(cur, "dca keeper after reopen", keeperAddr)
	call(cur, "no role after reopen", malloryAddr)
}

// Output:
// no role at deployment: rejected
// public before close: authorized
// public while closed: rejected
// dca keeper while closed: rejected
// dca keeper after reopen: authorized
// no role after reopen: rejected
