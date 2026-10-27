// PKGPATH: gno.land/r/demo/main

// DCA order - execution guards: TWAP price guard against an in-block
// sandwich, fail-closed oracle check, and the minimum gap between a group's
// rounds after a late execution.

package main

import (
	"chain/runtime"
	"strconv"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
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
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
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
	adminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm    = testing.NewUserRealm(adminAddr)
	poolAddr, _   = access.GetAddress(prbac.ROLE_POOL.String())
	routerAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	lpAddr        = testutils.TestAddress("lp")
	lpRealm       = testing.NewUserRealm(lpAddr)
	aliceAddr     = testutils.TestAddress("alice")
	aliceRealm    = testing.NewUserRealm(aliceAddr)
	keeperAddr    = testutils.TestAddress("keeper")
	keeperRealm   = testing.NewUserRealm(keeperAddr)
	attackerAddr  = testutils.TestAddress("attacker")
	attackerRealm = testing.NewUserRealm(attackerAddr)
	fooPath       = "gno.land/r/onbloc/foo.FOO"
	barPath       = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	groupID := fooPath + ":" + barPath + ":60"

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 10_000)
	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 1000, 10)

	println("[SCENARIO] 1. Price guard: a sandwich inside the block reverts the round")
	// The attacker dumps FOO to push the price, then tries to make the DCA
	// sell into it in the same block.
	received := swap(cur, attackerRealm, fooPath, barPath, 2_000_000)
	testing.SetRealm(attackerRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-023]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	})

	println("[SCENARIO] 2. Once the price returns near its TWAP, the round runs")
	swap(cur, attackerRealm, barPath, fooPath, received)
	testing.SetRealm(keeperRealm)
	in1, _ := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(1000), in1)
	t0 := time.Now().Unix()

	println("[SCENARIO] 3. Fail closed: without oracle history for the window, rounds revert")
	testing.SetRealm(adminRealm)
	dca.SetPriceGuard(cross(cur), 86400, 200)
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-024]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	})
	testing.SetRealm(adminRealm)
	dca.SetPriceGuard(cross(cur), 300, 200)
	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0) // round 2 at t0+60

	testing.SkipHeights(minute / 5)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0) // round 3 at t0+120

	println("[SCENARIO] 4. Execution gap: a late round does not let the next one run right after")
	// The next slot is t0+180. Execute 50s late, at t0+230.
	testing.SkipHeights(22)
	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(t0+230, time.Now().Unix())

	// Without the gap the next slot would be t0+240, only 10s later.
	// The default gap is 50% of the interval, so the round moves to t0+300.
	eq(t0+300, mustGroup(dca.GetGroup(groupID)).NextExecutionTimestamp())
	testing.SkipHeights(2)
	aborts(cur, "[GNOSWAP-ORDER-DCA-010]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	})
	testing.SkipHeights(12)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	// The order joined at round 0, so it has executed 5 of its 10 rounds.
	eq(uint64(0), mustOrder(dca.GetOrder(orderID)).StartRound())
	eq(uint64(5), mustGroup(dca.GetGroup(groupID)).Round())

	println("[SCENARIO] done")
}

// swap sells amountIn of inputToken for outputToken as realmUser and returns the output.
func swap(cur realm, realmUser runtime.Realm, inputToken string, outputToken string, amountIn int64) int64 {
	user := realmUser.Address()

	testing.SetRealm(adminRealm)
	if inputToken == fooPath {
		foo.Transfer(cross(cur), user, amountIn)
	} else {
		bar.Transfer(cross(cur), user, amountIn)
	}

	testing.SetRealm(realmUser)
	if inputToken == fooPath {
		foo.Approve(cross(cur), poolAddr, maxApprove)
		foo.Approve(cross(cur), routerAddr, maxApprove)
	} else {
		bar.Approve(cross(cur), poolAddr, maxApprove)
		bar.Approve(cross(cur), routerAddr, maxApprove)
	}

	_, out := router.ExactInSingleSwapRoute(
		cross(cur),
		inputToken,
		outputToken,
		strconv.FormatInt(amountIn, 10),
		inputToken+":"+outputToken+":500",
		"0",
		"0",
		time.Now().Unix()+3600,
		"",
	)

	amountOut, err := strconv.ParseInt(out, 10, 64)
	if err != nil {
		panic(err)
	}
	if amountOut < 0 {
		amountOut = -amountOut
	}

	return amountOut
}

// Assertion helpers panic so a failure aborts the filetest; uassert with a
// bare testing.T only records errors and would let the scenario pass.
func mustGroup(group *pdca.Group, err error) *pdca.Group {
	if err != nil {
		panic(err.Error())
	}

	return group
}

func mustOrder(order *pdca.Order, err error) *pdca.Order {
	if err != nil {
		panic(err.Error())
	}

	return order
}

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
// [SCENARIO] 1. Price guard: a sandwich inside the block reverts the round
// [SCENARIO] 2. Once the price returns near its TWAP, the round runs
// [SCENARIO] 3. Fail closed: without oracle history for the window, rounds revert
// [SCENARIO] 4. Execution gap: a late round does not let the next one run right after
// [SCENARIO] done
