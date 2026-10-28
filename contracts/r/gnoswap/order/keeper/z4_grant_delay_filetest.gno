// PKGPATH: gno.land/r/gnoswap/order/dca
// A member granted under a grant delay is rejected until its activation time.
package dca

import (
	"testing"
	"time"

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

const grantDelay = 60 // seconds

// blockTime is the block interval used by testing.SkipHeights, in seconds.
const blockTime = 5

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
	keeper.SetRoleGrantDelay(cross(cur), keeper.DCAKeeperRole, grantDelay)

	// The new grant delay takes effect after the MinSetback (5 days).
	testing.SkipHeights(5 * 24 * 60 * 60 / blockTime)
	println("grant delay:", keeper.GetRoleGrantDelay(keeper.DCAKeeperRole))

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	since := keeper.GetRoleMemberSince(keeper.DCAKeeperRole, keeperAddr)
	println("activates after delay:", since-time.Now().Unix() == grantDelay)

	call(cur, "before activation", keeperAddr)

	testing.SkipHeights(grantDelay/blockTime - 1)
	println("seconds until activation:", since-time.Now().Unix())
	call(cur, "last block before activation", keeperAddr)

	testing.SkipHeights(1)
	println("seconds until activation:", since-time.Now().Unix())
	call(cur, "at activation", keeperAddr)
}

// Output:
// grant delay: 60
// activates after delay: true
// before activation: rejected
// seconds until activation: 5
// last block before activation: rejected
// seconds until activation: 0
// at activation: authorized
