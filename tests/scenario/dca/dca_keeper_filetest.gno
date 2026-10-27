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
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
	minute     int64  = 60

	// Blocks advance 5 seconds; 61 blocks cover the default 300s TWAP window.
	twapWarmupHeights int64 = 61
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

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	groupID := fooPath + ":" + barPath + ":60"

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 10_000)
	dca.CreateOrder(cross(cur), fooPath, barPath, minute, 1000, 4)

	println("[SCENARIO] 1. Rounds are public by default; only admin manages keeper roles")
	eq(manager.PublicRole.Uint64(), keeper.GetTargetFunctionRole(keeper.DCATarget, keeper.SelectorExecuteGroup).Uint64())
	testing.SetRealm(keeperRealm)
	aborts(cur, "unauthorized", func() {
		keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
	})
	aborts(cur, "unauthorized", func() { keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr) })

	println("[SCENARIO] 2. Restricted to the DCA keeper role, other callers cannot run rounds")
	testing.SetRealm(adminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-025]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })

	println("[SCENARIO] 3. A DCA keeper runs the round; a limit keeper cannot")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-025]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	ok(keeper.HasRole(keeper.DCAKeeperRole, keeperAddr), "keeper granted")
	testing.SetRealm(keeperRealm)
	executedAmountIn, _ := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(1000), executedAmountIn)

	println("[SCENARIO] 4. A custom role can be added and assigned")
	testing.SetRealm(adminRealm)
	customRoleID := keeper.AddRole(cross(cur), "DCA_BACKUP_KEEPER")
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, customRoleID)
	keeper.GrantRole(cross(cur), customRoleID, bobAddr)
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-025]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	testing.SetRealm(bobRealm)
	executedAmountIn, _ = dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(1000), executedAmountIn)

	println("[SCENARIO] 5. Revoked keepers are rejected until rounds are public again")
	testing.SetRealm(adminRealm)
	keeper.RevokeRole(cross(cur), customRoleID, bobAddr)
	testing.SkipHeights(minute / 5)
	testing.SetRealm(bobRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-025]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })

	testing.SetRealm(adminRealm)
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, manager.PublicRole)
	testing.SetRealm(bobRealm)
	executedAmountIn, _ = dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(1000), executedAmountIn)

	println("[SCENARIO] done")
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
	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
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

	// Grow the oracle buffer and let a full TWAP window pass,
	// so the default price guard can evaluate rounds.
	pool.IncreaseObservationCardinalityNext(cross(cur), barPath, fooPath, fee500, 32)
	testing.SkipHeights(twapWarmupHeights)
}

// Output:
// [SCENARIO] 1. Rounds are public by default; only admin manages keeper roles
// [SCENARIO] 2. Restricted to the DCA keeper role, other callers cannot run rounds
// [SCENARIO] 3. A DCA keeper runs the round; a limit keeper cannot
// [SCENARIO] 4. A custom role can be added and assigned
// [SCENARIO] 5. Revoked keepers are rejected until rounds are public again
// [SCENARIO] done
