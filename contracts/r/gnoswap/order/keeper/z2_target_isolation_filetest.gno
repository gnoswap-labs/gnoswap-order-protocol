// PKGPATH: gno.land/r/gnoswap/order/limit
// Roles assigned on the DCA target do not apply to another order realm with the same selector.
package limit

import (
	"testing"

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

const limitTarget = "gno.land/r/gnoswap/order/limit"

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)

	// ExecuteGroup is unassigned on this realm, so it defaults to AdminRole.
	call(cur, "dca keeper on unassigned target", keeperAddr)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.SetTargetFunctionRole(cross(cur), limitTarget, keeper.SelectorExecuteGroup, keeper.LimitKeeperRole)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, limitAddr)

	call(cur, "dca keeper", keeperAddr)
	call(cur, "limit keeper", limitAddr)
}

// Output:
// dca keeper on unassigned target: rejected
// dca keeper: rejected
// limit keeper: authorized
