// PKGPATH: gno.land/r/demo/main

// DCA order - cancellation refunds, exact escrow of the order input,
// admin-only configuration, and input validation.

package main

import (
	"chain/runtime"
	"strings"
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

const IntervalHourForTest int64 = 3600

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

func main(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)

	setupPoolAndLiquidity(cur)

	groupID := fooPath + ":" + barPath + ":60:0"

	println("[SCENARIO] 1. Input validation")
	fund(cur, aliceRealm, aliceAddr, 1_000_000)
	testing.SetRealm(aliceRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-003]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 120, 0, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-002]", func() { dca.CreateOrder(cross(cur), fooPath, fooPath, minute, 0, 1000, 3) })
	// No pool connects FOO and BAZ.
	aborts(cur, "[GNOSWAP-ORDER-DCA-001]", func() {
		dca.CreateOrder(cross(cur), fooPath, "gno.land/r/onbloc/baz.BAZ", minute, 0, 1000, 3)
	})
	aborts(cur, "[GNOSWAP-ORDER-DCA-004]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 0, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-004]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, -5, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 0) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1_001) }) // default max 1000
	// Daily orders pick an hour; other offsets are rejected.
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 30, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, 1800, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, 86400, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, -3600, 1000, 3) })
	aborts(cur, "int64 multiplication overflow", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 9_000_000_000_000_000_000, 2) })
	eq(0, len(dca.GetGroupIDs(0, 10)))

	println("[SCENARIO] 2. Admin-only configuration")
	aborts(cur, "unauthorized", func() { dca.SetMinExecutionGapRate(cross(cur), 2_500) })
	aborts(cur, "unauthorized", func() { dca.SetOrderLimits(cross(cur), 1, 100) })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetMinExecutionGapRate(cross(cur), 10_001) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetOrderLimits(cross(cur), 0, 100) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetOrderLimits(cross(cur), 1, 10_001) })
	dca.SetOrderLimits(cross(cur), 100, 20)
	config := dca.GetConfig()
	eq(int64(5_000), config.MinExecutionGapRate()) // unchanged by the rejected calls
	eq(int64(100), config.MinAmountPerExecution())
	eq(int64(20), config.MaxExecutionCount())
	println("[INFO] config: minExecutionGapRate", config.MinExecutionGapRate(),
		"minAmountPerExecution", config.MinAmountPerExecution(),
		"maxExecutionCount", config.MaxExecutionCount())

	testing.SetRealm(aliceRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-004]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 99, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 21) })

	println("[SCENARIO] 3. Orders escrow exactly their input")

	aliceBefore := foo.BalanceOf(aliceAddr)
	aliceID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 5)

	eq(aliceBefore-5000, foo.BalanceOf(aliceAddr))

	fund(cur, bobRealm, bobAddr, 1_000_000)
	testing.SetRealm(bobRealm)

	bobID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 2000, 5)
	eq(int64(5000+10000), foo.BalanceOf(dca.Address()))
	eq("1", joinIDs(dca.GetOrderIDsByOwner(aliceAddr, 0, 10)))
	eq("", joinIDs(dca.GetOrderIDsByOwner(aliceAddr, 1, 10)))
	eq("2", joinIDs(dca.GetOrderIDsByOwner(bobAddr, 0, 10)))
	eq("1,2", joinIDs(dca.GetOrderIDsByGroup(groupID, 0, 10)))

	println("[SCENARIO] 4. Two rounds execute, then Alice cancels")
	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)
	// A floor quoted for a different input reverts before any state change,
	// so the keeper quotes the 3000 round again.
	// (A failing floor is not exercised here: filetest revive keeps the
	// partial state of a call that aborts mid-swap, which a chain reverts.)
	aborts(cur, "[GNOSWAP-ORDER-DCA-032]", func() { dca.ExecuteGroup(cross(cur), groupID, 2000, 1940) })
	in1, out1 := dca.ExecuteGroup(cross(cur), groupID, 3000, 2910)
	ok(out1 >= 2910, "quoted floor must hold")
	eq(int64(3000), in1)
	testing.SkipHeights(minute / 5)

	_, out2 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	testing.SetRealm(bobRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-008]", func() { dca.CancelOrder(cross(cur), aliceID) })

	testing.SetRealm(aliceRealm)

	aliceFooBefore := foo.BalanceOf(aliceAddr)
	expectedAliceOut := dca.GetClaimableAmount(aliceID)
	refund, claimed := dca.CancelOrder(cross(cur), aliceID)
	eq(int64(3*1000), refund)
	eq(expectedAliceOut, claimed)
	ok(claimed*3 <= out1+out2 && out1+out2-claimed*3 <= 3*2, "alice owns one third of rounds 1-2")
	eq(aliceFooBefore+3000, foo.BalanceOf(aliceAddr))
	eq(claimed, bar.BalanceOf(aliceAddr))
	ok(!orderExists(aliceID), "cancelled orders are deleted")
	eq(int64(2000), mustGroup(dca.GetGroup(groupID)).OrderAmount()) // group order amount drops to bob only
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() { dca.CancelOrder(cross(cur), aliceID) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() { dca.Claim(cross(cur), aliceID) })

	println("[SCENARIO] 5. Bob's remaining rounds sell only his input")
	testing.SetRealm(keeperRealm)

	for i := 0; i < 3; i++ {
		testing.SkipHeights(minute / 5)

		in, _ := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
		eq(int64(2000), in)
		// A second executor learns the round already ran.
		aborts(cur, "[GNOSWAP-ORDER-DCA-010]", func() { dca.ExecuteGroup(cross(cur), groupID, 1234, 1) })
	}

	eq(int64(0), mustGroup(dca.GetGroup(groupID)).OrderAmount()) // group idle after bob's last round

	println("[SCENARIO] 6. Cancelling a fully executed order completes it with no refund")
	testing.SetRealm(bobRealm)

	bobRefund, bobClaimed := dca.CancelOrder(cross(cur), bobID)
	eq(int64(0), bobRefund)
	ok(bobClaimed > 0, "bob receives output")
	ok(!orderExists(bobID), "completed orders are deleted")

	// Every input was sold or refunded; only output rounding dust remains.
	eq(int64(0), foo.BalanceOf(dca.Address()))
	ok(bar.BalanceOf(dca.Address()) <= 5, "only rounding dust remains")

	println("[SCENARIO] done")
}

func fund(cur realm, userRealm runtime.Realm, user address, amount int64) {
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), user, amount)
	testing.SetRealm(userRealm)
	foo.Approve(cross(cur), dca.Address(), amount)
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
	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}
}

// dueIDs joins the IDs of the groups returned by GetExecutableGroups.
func dueIDs(groups []*pdca.Group, err error) string {
	if err != nil {
		panic(err.Error())
	}

	ids := []string{}
	for _, group := range groups {
		ids = append(ids, group.ID())
	}

	return strings.Join(ids, ",")
}

// joinIDs joins the order IDs returned by an order ID getter.
func joinIDs(orderIDs []uint64) string {
	ids := []string{}
	for _, orderID := range orderIDs {
		ids = append(ids, ufmt.Sprintf("%d", orderID))
	}

	return strings.Join(ids, ",")
}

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

// orderExists reports whether an order is still stored.
func orderExists(orderID uint64) bool {
	_, err := dca.GetOrder(orderID)
	return err == nil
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
// [SCENARIO] 1. Input validation
// [SCENARIO] 2. Admin-only configuration
// [INFO] config: minExecutionGapRate 5000 minAmountPerExecution 100 maxExecutionCount 20
// [SCENARIO] 3. Orders escrow exactly their input
// [SCENARIO] 4. Two rounds execute, then Alice cancels
// [SCENARIO] 5. Bob's remaining rounds sell only his input
// [SCENARIO] 6. Cancelling a fully executed order completes it with no refund
// [SCENARIO] done
