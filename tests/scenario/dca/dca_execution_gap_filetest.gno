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
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

var (
	groupID = fooPath + ":" + barPath + ":60:0"

	orderID uint64
	t0      int64
)

func main(cur realm) {
	setup(cur)
	runRoundsOnCadence(cur)
	keepGapAfterLateRound(cur)
	setZeroGap(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper")

	setupPoolAndLiquidity(cur)
	info("CreatePool BAR/FOO fee 500 at tick 0 by admin")
	detail("mint", "lp adds 10000000 FOO and 10000000 BAR in ticks [-10000, 10000]")

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 10_000)
	orderID = dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 10)

	order := mustOrder(dca.GetOrder(orderID))

	info("CreateOrder by alice")
	detail("input", "FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 10 rounds")
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, rounds %d-%d, deposit 10000 FOO, next round at %d",
		orderID, order.StartRound()+1, order.EndRound(), mustGroup(dca.GetGroup(groupID)).NextExecutionTimestamp()))
	println()
}

func runRoundsOnCadence(cur realm) {
	println("[SCENARIO] 1. Rounds run on the interval cadence")
	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)

	executedAmountIn, _ := executeGroup(cur)
	eq(int64(1000), executedAmountIn)

	t0 = time.Now().Unix()

	for i := 0; i < 2; i++ {
		testing.SkipHeights(minute / 5)
		executeGroup(cur) // rounds 2 and 3 at t0+60, t0+120
	}

	println()
}

func keepGapAfterLateRound(cur realm) {
	println("[SCENARIO] 2. Execution gap: a late round does not let the next one run right after")
	// The next slot is t0+180. Execute 50s late, at t0+230.
	testing.SkipHeights(22)
	executeGroup(cur)
	eq(t0+230, time.Now().Unix())

	// Without the gap the next slot would be t0+240, only 10s later.
	// The default gap is 50% of the interval, so the round moves to t0+300.
	eq(t0+300, mustGroup(dca.GetGroup(groupID)).NextExecutionTimestamp())
	testing.SkipHeights(2)
	aborts(cur, "[GNOSWAP-ORDER-DCA-009]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	})
	testing.SkipHeights(12)
	executeGroup(cur) // round 5 at t0+300
	println()
}

func setZeroGap(cur realm) {
	println("[SCENARIO] 3. Only admin sets the gap; a zero gap keeps the plain cadence")
	aborts(cur, "unauthorized", func() { dca.SetMinExecutionGapRate(cross(cur), 0) })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetMinExecutionGapRate(cross(cur), pdca.BasisPointDenominator+1) })
	dca.SetMinExecutionGapRate(cross(cur), 0)
	eq(int64(0), dca.GetConfig().MinExecutionGapRate())
	info("SetMinExecutionGapRate 0 bps by admin")
	detail("config", ufmt.Sprintf("minExecutionGapRate %d bps", dca.GetConfig().MinExecutionGapRate()))

	// The next slot is t0+360. Execute 50s late, at t0+410;
	// without a gap the next round is due at the next slot, t0+420.
	testing.SkipHeights(22)
	testing.SetRealm(keeperRealm)
	executeGroup(cur)
	eq(t0+410, time.Now().Unix())
	eq(t0+420, mustGroup(dca.GetGroup(groupID)).NextExecutionTimestamp())
	testing.SkipHeights(2)
	executeGroup(cur)

	// The order joined at round 0, so it has executed 7 of its 10 rounds.
	eq(uint64(0), mustOrder(dca.GetOrder(orderID)).StartRound())
	eq(uint64(7), mustGroup(dca.GetGroup(groupID)).Round())
	info(ufmt.Sprintf("Order #%d has run %d of its 10 rounds", orderID, mustGroup(dca.GetGroup(groupID)).Round()))
	println()
}

// executeGroup runs the group's next round as the keeper and prints it,
// with the time relative to t0, the first round.
func executeGroup(cur realm) (int64, int64) {
	in, out := dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	group := mustGroup(dca.GetGroup(groupID))
	now := time.Now().Unix()

	info("ExecuteGroup FOO>BAR:60:0 by keeper")
	detail("input", "expectedAmountIn 0, amountOutMin 0")

	if t0 == 0 {
		detail("round", ufmt.Sprintf("%d at t0 = %d, sold %d FOO, orders receive %d BAR", group.Round(), now, in, out))
		detail("next", ufmt.Sprintf("round at t0+%d", group.NextExecutionTimestamp()-now))
	} else {
		detail("round", ufmt.Sprintf("%d at t0+%d, sold %d FOO, orders receive %d BAR", group.Round(), now-t0, in, out))
		detail("next", ufmt.Sprintf("round at t0+%d", group.NextExecutionTimestamp()-t0))
	}

	return in, out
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
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin
//     mint    : lp adds 10000000 FOO and 10000000 BAR in ticks [-10000, 10000]
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 10 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-10, deposit 10000 FOO, next round at 1234567920
//
// [SCENARIO] 1. Rounds run on the interval cadence
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 1 at t0 = 1234567920, sold 1000 FOO, orders receive 998 BAR
//     next    : round at t0+60
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 2 at t0+60, sold 1000 FOO, orders receive 998 BAR
//     next    : round at t0+120
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 3 at t0+120, sold 1000 FOO, orders receive 998 BAR
//     next    : round at t0+180
//
// [SCENARIO] 2. Execution gap: a late round does not let the next one run right after
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 4 at t0+230, sold 1000 FOO, orders receive 998 BAR
//     next    : round at t0+300
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 5 at t0+300, sold 1000 FOO, orders receive 998 BAR
//     next    : round at t0+360
//
// [SCENARIO] 3. Only admin sets the gap; a zero gap keeps the plain cadence
// [EXPECT] reverted with "unauthorized"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetMinExecutionGapRate 0 bps by admin
//     config  : minExecutionGapRate 0 bps
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 6 at t0+410, sold 1000 FOO, orders receive 998 BAR
//     next    : round at t0+420
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 7 at t0+420, sold 1000 FOO, orders receive 998 BAR
//     next    : round at t0+480
// [INFO] Order #1 has run 7 of its 10 rounds
//
// [SCENARIO] done
