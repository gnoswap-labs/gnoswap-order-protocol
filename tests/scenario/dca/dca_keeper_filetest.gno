// PKGPATH: gno.land/r/demo/main

// DCA order - keeper roles: gno.land/r/gnoswap/order/keeper restricts
// ExecuteGroup to accounts holding a keeper role when admin assigns one.

package main

import (
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	"gno.land/p/gnoswap/order/access/manager/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/dca/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/order/whitelist"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
	minute     int64  = 60
)

var t = &testing.T{}

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	poolAddr, _  = access.GetAddress(prbac.ROLE_POOL.String())
	lpAddr       = testutils.TestAddress("lp")
	lpRealm      = testing.NewUserRealm(lpAddr)
	aliceAddr    = testutils.TestAddress("alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

var (
	groupID      = fooPath + ":" + barPath + ":60:0"
	customRoleID manager.RoleId
)

func main(cur realm) {
	setup(cur)
	restrictRoundsToKeepers(cur)
	rejectCallersWithoutRole(cur)
	runRoundAsDCAKeeper(cur)
	assignCustomRole(cur)
	reopenRoundsAfterRevoke(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	setupPoolAndLiquidity(cur)

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 10_000)

	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 4)

	info("CreateOrder by alice")
	detail("input", "FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds")
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, deposit 4000 FOO", orderID))
	skipToSlot(groupID)
	println()
}

func restrictRoundsToKeepers(cur realm) {
	println("[SCENARIO] 1. Rounds are restricted to DCA keepers from deployment; only admin manages keeper roles")

	role := keeper.GetTargetFunctionRole(keeper.DCATarget, keeper.SelectorExecuteGroup)
	eq(keeper.DCAKeeperRole.Uint64(), role.Uint64())
	info(ufmt.Sprintf("GetTargetFunctionRole dca/ExecuteGroup: role %d, DCAKeeperRole", role.Uint64()))

	testing.SetRealm(keeperRealm)
	info("SetTargetFunctionRole dca/ExecuteGroup to PublicRole by keeper")
	aborts(cur, "unauthorized", func() {
		keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	})
	info("GrantRole DCAKeeperRole to keeper by keeper")
	aborts(cur, "unauthorized", func() { keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr) })

	println()
}

func rejectCallersWithoutRole(cur realm) {
	println("[SCENARIO] 2. Without the DCA keeper role, callers cannot run rounds")

	tryExecuteGroup(cur, "keeper")

	println()
}

func runRoundAsDCAKeeper(cur realm) {
	println("[SCENARIO] 3. A DCA keeper runs the round; a limit keeper cannot")

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	info("GrantRole LimitKeeperRole to keeper by admin")
	testing.SetRealm(keeperRealm)
	tryExecuteGroup(cur, "keeper")

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	ok(keeper.HasRole(keeper.DCAKeeperRole, keeperAddr), "keeper granted")
	info("GrantRole DCAKeeperRole to keeper by admin")
	testing.SetRealm(keeperRealm)
	executeGroup(cur, "keeper")

	println()
}

func assignCustomRole(cur realm) {
	println("[SCENARIO] 4. A custom role can be added and assigned")

	testing.SetRealm(adminRealm)

	customRoleID = keeper.AddRole(cross(cur), "DCA_BACKUP_KEEPER")
	info(ufmt.Sprintf("AddRole DCA_BACKUP_KEEPER by admin: role %d", customRoleID.Uint64()))
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, customRoleID)
	info("SetTargetFunctionRole dca/ExecuteGroup to DCA_BACKUP_KEEPER by admin")
	keeper.GrantRole(cross(cur), customRoleID, bobAddr)
	info("GrantRole DCA_BACKUP_KEEPER to bob by admin")
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)
	tryExecuteGroup(cur, "keeper")
	testing.SetRealm(bobRealm)
	executeGroup(cur, "bob")

	println()
}

func reopenRoundsAfterRevoke(cur realm) {
	println("[SCENARIO] 5. Revoked keepers are rejected until rounds are public again")

	testing.SetRealm(adminRealm)
	keeper.RevokeRole(cross(cur), customRoleID, bobAddr)
	info("RevokeRole DCA_BACKUP_KEEPER from bob by admin")
	testing.SkipHeights(minute / 5)
	testing.SetRealm(bobRealm)
	tryExecuteGroup(cur, "bob")

	testing.SetRealm(adminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	info("SetTargetFunctionRole dca/ExecuteGroup to PublicRole by admin")
	testing.SetRealm(bobRealm)
	executeGroup(cur, "bob")

	println()
}

// executeGroup runs the round as caller and checks it sold alice's 1000 FOO.
func executeGroup(cur realm, caller string) {
	executedAmountIn, executedAmountOut := dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	eq(int64(1000), executedAmountIn)
	info("ExecuteGroup FOO>BAR:60:0 by " + caller)
	detail("input", "expectedAmountIn 0, amountOutMin 0")
	detail("result", ufmt.Sprintf("sold %d FOO, orders receive %d BAR", executedAmountIn, executedAmountOut))
}

// tryExecuteGroup expects ExecuteGroup by caller to revert with 016.
func tryExecuteGroup(cur realm, caller string) {
	info("ExecuteGroup FOO>BAR:60:0 by " + caller)
	detail("input", "expectedAmountIn 0, amountOutMin 0")
	aborts(cur, "[GNOSWAP-ORDER-DCA-016]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
}

// skipToSlot skips blocks (5s each) until the group's next round is due:
// a new group waits for the first slot of its interval.
func skipToSlot(groupID string) {
	group, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	wait := group.NextExecutionTimestamp() - time.Now().Unix()
	if wait > 0 {
		testing.SkipHeights((wait + 4) / 5)
	}
}

// Assertion helpers panic so a failure aborts the filetest; uassert with a
// bare testing.T only records errors and would let the scenario pass.
func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func ok(cond bool, msg string) {
	if !cond {
		panic("assertion failed: " + msg)
	}
}

func aborts(cur realm, substr string, fn func()) {
	// An empty substring would match any failure, including an unexpected panic.
	if substr == "" {
		panic("aborts needs a non-empty expected error")
	}

	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}

	println("[EXPECT] reverted with \"" + substr + "\"")
}

// info prints an action line, "[INFO] <text>".
func info(text string) {
	println("[INFO] " + text)
}

// detail prints an indented "<key>: <value>" line under an action.
func detail(key string, value string) {
	for len(key) < 8 {
		key += " "
	}

	println("    " + key + ": " + value)
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, pool.GetPoolPath(barPath, fooPath, fee500))
	dca.SetPairPriceLimit(cross(cur), fooPath, barPath, "1")
	dca.SetPairPriceLimit(cross(cur), barPath, fooPath, "1")
	// The loose limit sits far from every pool price: turn the deviation check off.
	dca.SetMaxPoolPriceDeviationRate(cross(cur), 0)
	foo.Transfer(cross(cur), lpAddr, 50_000_000)
	bar.Transfer(cross(cur), lpAddr, 50_000_000)

	testing.SetRealm(lpRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee500,
		-10000,
		10000,
		"10000000",
		"10000000",
		"0",
		"0",
		time.Now().Unix()+3600,
		lpAddr,
		"",
	)
	info("CreatePool BAR/FOO fee 500 at tick 0 by admin; lp mints a position of 10000000 BAR and 10000000 FOO in ticks [-10000, 10000]")
}

// Output:
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin; lp mints a position of 10000000 BAR and 10000000 FOO in ticks [-10000, 10000]
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, deposit 4000 FOO
//
// [SCENARIO] 1. Rounds are restricted to DCA keepers from deployment; only admin manages keeper roles
// [INFO] GetTargetFunctionRole dca/ExecuteGroup: role 1, DCAKeeperRole
// [INFO] SetTargetFunctionRole dca/ExecuteGroup to PublicRole by keeper
// [EXPECT] reverted with "unauthorized"
// [INFO] GrantRole DCAKeeperRole to keeper by keeper
// [EXPECT] reverted with "unauthorized"
//
// [SCENARIO] 2. Without the DCA keeper role, callers cannot run rounds
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
//
// [SCENARIO] 3. A DCA keeper runs the round; a limit keeper cannot
// [INFO] GrantRole LimitKeeperRole to keeper by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
// [INFO] GrantRole DCAKeeperRole to keeper by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     result  : sold 1000 FOO, orders receive 998 BAR
//
// [SCENARIO] 4. A custom role can be added and assigned
// [INFO] AddRole DCA_BACKUP_KEEPER by admin: role 4
// [INFO] SetTargetFunctionRole dca/ExecuteGroup to DCA_BACKUP_KEEPER by admin
// [INFO] GrantRole DCA_BACKUP_KEEPER to bob by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by bob
//     input   : expectedAmountIn 0, amountOutMin 0
//     result  : sold 1000 FOO, orders receive 998 BAR
//
// [SCENARIO] 5. Revoked keepers are rejected until rounds are public again
// [INFO] RevokeRole DCA_BACKUP_KEEPER from bob by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by bob
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
// [INFO] SetTargetFunctionRole dca/ExecuteGroup to PublicRole by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by bob
//     input   : expectedAmountIn 0, amountOutMin 0
//     result  : sold 1000 FOO, orders receive 998 BAR
//
// [SCENARIO] done
