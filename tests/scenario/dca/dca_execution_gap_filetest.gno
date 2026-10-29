// PKGPATH: gno.land/r/demo/main

// DCA order - execution gap: the minimum gap between a group's rounds after
// a late execution, set by admin or governance with SetMinExecutionGapRate.

package main

import (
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
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)

	setupPoolAndLiquidity(cur)

	groupID := fooPath + ":" + barPath + ":60:0"

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 10_000)
	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 10)

	println("[SCENARIO] 1. Rounds run on the interval cadence")
	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)

	executedAmountIn, _ := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(1000), executedAmountIn)

	t0 := time.Now().Unix()

	for i := 0; i < 2; i++ {
		testing.SkipHeights(minute / 5)
		dca.ExecuteGroup(cross(cur), groupID, 0, 0) // rounds 2 and 3 at t0+60, t0+120
	}

	println("[SCENARIO] 2. Execution gap: a late round does not let the next one run right after")
	// The next slot is t0+180. Execute 50s late, at t0+230.
	testing.SkipHeights(22)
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
	dca.ExecuteGroup(cross(cur), groupID, 0, 0) // round 5 at t0+300

	println("[SCENARIO] 3. Only admin sets the gap; a zero gap keeps the plain cadence")
	aborts(cur, "unauthorized", func() { dca.SetMinExecutionGapRate(cross(cur), 0) })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMinExecutionGapRate(cross(cur), pdca.BasisPointDenominator+1) })
	dca.SetMinExecutionGapRate(cross(cur), 0)
	eq(int64(0), dca.GetConfig().MinExecutionGapRate())

	// The next slot is t0+360. Execute 50s late, at t0+410;
	// without a gap the next round is due at the next slot, t0+420.
	testing.SkipHeights(22)
	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(t0+410, time.Now().Unix())
	eq(t0+420, mustGroup(dca.GetGroup(groupID)).NextExecutionTimestamp())
	testing.SkipHeights(2)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	// The order joined at round 0, so it has executed 7 of its 10 rounds.
	eq(uint64(0), mustOrder(dca.GetOrder(orderID)).StartRound())
	eq(uint64(7), mustGroup(dca.GetGroup(groupID)).Round())

	println("[SCENARIO] done")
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
	dca.AddWhitelistedPool(cross(cur), pool.GetPoolPath(barPath, fooPath, fee500))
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
}

// Output:
// [SCENARIO] 1. Rounds run on the interval cadence
// [SCENARIO] 2. Execution gap: a late round does not let the next one run right after
// [SCENARIO] 3. Only admin sets the gap; a zero gap keeps the plain cadence
// [SCENARIO] done
