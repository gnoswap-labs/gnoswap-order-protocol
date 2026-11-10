// PKGPATH: gno.land/r/demo/main

// DCA order - manager settings with the deployment roles: the DCA manager
// role sets per-token minimum order sizes, the DCA keeper role runs rounds,
// and neither role can do the other's work.

package main

import (
	"testing"

	"gno.land/p/gnoswap/order/access/manager/v0"
	testutils "gno.land/p/nt/testutils/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice        = h.User("alice")
	managerAddr  = testutils.TestAddress("manager")
	managerRealm = testing.NewUserRealm(managerAddr)
)

func main(cur realm) {
	setup(cur)
	checkDeploymentRoles()
	setTokenMinimum(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	keeper.GrantRole(cross(cur), keeper.DCAManagerRole, managerAddr)
	h.Info("Setup by admin; manager granted DCAManagerRole")
	println()
}

func checkDeploymentRoles() {
	println("[SCENARIO] 1. Deployment assigns rounds to keepers, settings to managers")

	h.Eq(keeper.DCAKeeperRole.Uint64(), keeper.GetTargetFunctionRole(keeper.DCATarget, keeper.SelectorExecuteGroup).Uint64())

	for _, selector := range []manager.Selector{
		keeper.SelectorAddWhitelistedPool,
		keeper.SelectorRemoveWhitelistedPool,
		keeper.SelectorSetTokenMinAmountPerExecution,
	} {
		h.Eq(keeper.DCAManagerRole.Uint64(), keeper.GetTargetFunctionRole(keeper.DCATarget, selector).Uint64())
	}

	h.Info("ExecuteGroup: DCA_ORDER_KEEPER")
	h.Info("AddWhitelistedPool, RemoveWhitelistedPool, SetTokenMinAmountPerExecution: DCA_ORDER_MANAGER")
	println()
}

func setTokenMinimum(cur realm) {
	println("[SCENARIO] 2. The manager sets a FOO minimum; the keeper cannot")

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-016]", func() { dca.SetTokenMinAmountPerExecution(cross(cur), h.FooPath, 5_000) })

	testing.SetRealm(managerRealm)
	dca.SetTokenMinAmountPerExecution(cross(cur), h.FooPath, 5_000)
	h.Eq(int64(5_000), dca.GetTokenMinAmountPerExecution(h.FooPath))
	h.Eq(int64(5_000), dca.GetMinAmountPerExecution(h.FooPath))
	h.Eq(dca.GetConfig().MinAmountPerExecution(), dca.GetMinAmountPerExecution(h.BarPath))
	h.Info("SetTokenMinAmountPerExecution FOO 5000 by manager")

	testing.SetRealm(alice)
	h.Fund(0, cur, h.FooPath, 4_999*2)
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 4_999, 2) })
	h.Info("CreateOrder of 4999 FOO per round by alice: rejected")

	h.Fund(0, cur, h.FooPath, 5_000*3)
	dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 5_000, 3)
	h.Info("CreateOrder of 5000 FOO per round, 3 rounds, by alice: order #1")
	println()
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] Setup by admin; manager granted DCAManagerRole
//
// [SCENARIO] 1. Deployment assigns rounds to keepers, settings to managers
// [INFO] ExecuteGroup: DCA_ORDER_KEEPER
// [INFO] AddWhitelistedPool, RemoveWhitelistedPool, SetTokenMinAmountPerExecution: DCA_ORDER_MANAGER
//
// [SCENARIO] 2. The manager sets a FOO minimum; the keeper cannot
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
// [INFO] SetTokenMinAmountPerExecution FOO 5000 by manager
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [INFO] CreateOrder of 4999 FOO per round by alice: rejected
// [INFO] CreateOrder of 5000 FOO per round, 3 rounds, by alice: order #1
//
// [SCENARIO] done
