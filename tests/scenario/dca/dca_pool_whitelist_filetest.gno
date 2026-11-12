// PKGPATH: gno.land/r/demo/main

// DCA orders need a pool in the shared whitelist for their pair, and rounds
// choose only among its pools. Admin and whitelist managers manage the list;
// one account may hold both the DCA keeper and whitelist manager roles.

package main

import (
	"strings"
	"testing"
	"time"

	rotree "gno.land/p/nt/bptree/rotree/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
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
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	fee3000    uint32 = 3000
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
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	clearWhitelist(cur)
	shallowPool := setupPool(cur, fee500, "100000") // low fee, thin liquidity
	deepPool := setupPool(cur, fee3000, "10000000") // higher fee, deep liquidity
	groupID := fooPath + ":" + barPath + ":60:0"

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 100_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 100_000)

	println("[SCENARIO] 1. The shared whitelist starts empty, so no order can be created")
	eq(0, whitelist.GetWhitelistedPools(whitelist.TargetDCA).Size())
	aborts(cur, "[GNOSWAP-ORDER-DCA-001]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 5) })

	println("[SCENARIO] 2. Whitelist changes are restricted to admin and whitelist managers from deployment")
	eq(keeper.WhitelistManagerRole.Uint64(), keeper.GetTargetFunctionRole(keeper.WhitelistTarget, keeper.SelectorAddWhitelistedPool).Uint64())
	eq(keeper.WhitelistManagerRole.Uint64(), keeper.GetTargetFunctionRole(keeper.WhitelistTarget, keeper.SelectorRemoveWhitelistedPool).Uint64())

	// The keeper role alone runs rounds but does not manage the whitelist.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)

	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-WHITELIST-001]", func() { whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, shallowPool) })

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.WhitelistManagerRole, keeperAddr)
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, shallowPool)

	// Without a price limit the pair cannot take orders.
	testing.SetRealm(aliceRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-027]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 5) })

	testing.SetRealm(keeperRealm)
	dca.SetPairPriceLimit(cross(cur), fooPath, barPath, "1")
	dca.SetPairPriceLimit(cross(cur), barPath, fooPath, "1")

	testing.SetRealm(adminRealm)
	// The loose limit sits far from every pool price: turn the deviation check off.
	dca.SetMaxPoolPriceDeviationRate(cross(cur), 0)

	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-WHITELIST-002]", func() { whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, shallowPool) })
	aborts(cur, "[GNOSWAP-ORDER-WHITELIST-002]", func() {
		whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, pool.GetPoolPath(barPath, fooPath, 100))
	})
	ok(whitelist.IsWhitelistedPool(whitelist.TargetDCA, shallowPool), "admin whitelisted the shallow pool")
	ok(!whitelist.IsWhitelistedPool(whitelist.TargetDCA, deepPool), "the deep pool is not whitelisted yet")

	println("[SCENARIO] 3. With a whitelisted pool, orders are created and rounds skip pools off the whitelist")
	testing.SetRealm(aliceRealm)
	dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 5)
	skipToSlot(groupID)

	quote := dca.GetExecutionQuote(groupID)
	eq(shallowPool, field(quote, "selectedPool"))
	ok(!strings.Contains(quote, deepPool), quote)

	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)

	println("[SCENARIO] 4. A whitelist manager adds the deep pool, and the next round picks it by quote")
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, deepPool)
	// Pool paths are listed in key order: ":3000" sorts before ":500".
	eq(deepPool+","+shallowPool, treeKeys(whitelist.GetWhitelistedPools(whitelist.TargetDCA)))
	skipToSlot(groupID)
	eq(deepPool, field(dca.GetExecutionQuote(groupID), "selectedPool"))
	dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)

	println("[SCENARIO] 5. Removing every pool of the pair blocks new orders and reverts rounds")
	whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetDCA, deepPool)
	whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetDCA, shallowPool)
	aborts(cur, "[GNOSWAP-ORDER-WHITELIST-002]", func() { whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetDCA, shallowPool) })
	eq(0, whitelist.GetWhitelistedPools(whitelist.TargetDCA).Size())

	skipToSlot(groupID)
	aborts(cur, "[GNOSWAP-ORDER-DCA-017]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })

	testing.SetRealm(aliceRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-001]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 1) })

	println("[SCENARIO] 6. Revoked whitelist managers cannot change the list; admin restores it and rounds resume")
	testing.SetRealm(adminRealm)
	keeper.RevokeRole(cross(cur), keeper.WhitelistManagerRole, keeperAddr)

	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-WHITELIST-001]", func() { whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, deepPool) })

	testing.SetRealm(adminRealm)
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, deepPool)

	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)

	group, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	eq(uint64(3), group.Round())

	println("[SCENARIO] done")
}

func clearWhitelist(cur realm) {
	testing.SetRealm(adminRealm)

	poolPaths := []string{}
	whitelist.GetWhitelistedPools(whitelist.TargetDCA).Iterate("", "", func(poolPath string, _ any) bool {
		poolPaths = append(poolPaths, poolPath)
		return false
	})

	for _, poolPath := range poolPaths {
		whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetDCA, poolPath)
	}
}

// field extracts a string field from a flat JSON object.
func field(jsonText string, key string) string {
	marker := `"` + key + `":"`

	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}

	start += len(marker)

	return jsonText[start : start+strings.Index(jsonText[start:], `"`)]
}

// setupPool creates the BAR/FOO pool of a fee tier at tick 0, adds liquidity,
// and returns the pool path. The pool is not whitelisted.
func setupPool(cur realm, fee uint32, liquidity string) string {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), lpAddr, 50_000_000)
	bar.Transfer(cross(cur), lpAddr, 50_000_000)

	testing.SetRealm(lpRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee,
		-12000,
		12000,
		liquidity,
		liquidity,
		"0",
		"0",
		time.Now().Unix()+3600,
		lpAddr,
		"",
	)

	return pool.GetPoolPath(barPath, fooPath, fee)
}

// skipToSlot skips blocks (5s each) until the group's next round is due,
// and at least one block: pools reject two swaps at the same time.
func skipToSlot(groupID string) {
	group, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	wait := group.NextExecutionTimestamp() - time.Now().Unix()
	if wait < 5 {
		wait = 5
	}

	testing.SkipHeights((wait + 4) / 5)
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

// treeKeys joins the keys of a read-only tree in key order.
func treeKeys(tree *rotree.ReadOnlyTree) string {
	keys := []string{}
	tree.Iterate("", "", func(key string, _ any) bool {
		keys = append(keys, key)
		return false
	})

	return strings.Join(keys, ",")
}

// Output:
// [SCENARIO] 1. The shared whitelist starts empty, so no order can be created
// [SCENARIO] 2. Whitelist changes are restricted to admin and whitelist managers from deployment
// [SCENARIO] 3. With a whitelisted pool, orders are created and rounds skip pools off the whitelist
// [SCENARIO] 4. A whitelist manager adds the deep pool, and the next round picks it by quote
// [SCENARIO] 5. Removing every pool of the pair blocks new orders and reverts rounds
// [SCENARIO] 6. Revoked whitelist managers cannot change the list; admin restores it and rounds resume
// [SCENARIO] done
