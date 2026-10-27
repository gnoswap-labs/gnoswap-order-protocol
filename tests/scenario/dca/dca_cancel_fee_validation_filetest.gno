// PKGPATH: gno.land/r/demo/main

// DCA order - cancellation refunds, prepaid creation fee, admin-only
// configuration, and input validation.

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
	aborts(cur, "[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 10_001) })
	// Daily orders pick an hour; other offsets are rejected.
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 30, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, 1800, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, 86400, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, -3600, 1000, 3) })
	aborts(cur, "int64 multiplication overflow", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 9_000_000_000_000_000_000, 2) })
	eq(0, len(dca.GetGroupIDs(0, 10)))

	println("[SCENARIO] 2. Admin-only configuration")
	aborts(cur, "unauthorized", func() { dca.SetCreationFeeRate(cross(cur), 50) })
	aborts(cur, "unauthorized", func() { dca.SetOrderLimits(cross(cur), 1, 100) })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetCreationFeeRate(cross(cur), 1001) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-012]", func() { dca.SetOrderLimits(cross(cur), 0, 100) })
	dca.SetCreationFeeRate(cross(cur), 50) // 0.5%
	dca.SetOrderLimits(cross(cur), 100, 20)
	config := mustConfig(dca.GetConfig())
	eq(int64(50), config.CreationFeeRate())
	eq(int64(100), config.MinAmountPerExecution())
	eq(int64(20), config.MaxExecutionCount())
	println("[INFO] config: creationFeeRate", config.CreationFeeRate(),
		"minAmountPerExecution", config.MinAmountPerExecution(),
		"maxExecutionCount", config.MaxExecutionCount())

	testing.SetRealm(aliceRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-004]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 99, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 1000, 21) })

	println("[SCENARIO] 3b. The creation fee rounds up in favor of the protocol")
	feeProbeBefore := foo.BalanceOf(aliceAddr)
	probeID := dca.CreateOrder(cross(cur), fooPath, barPath, IntervalHourForTest, 199, 1) // 199 * 0.5% = 0.995 -> 1
	eq(feeProbeBefore-199-1, foo.BalanceOf(aliceAddr))
	eq(int64(1), dca.GetPendingCreationFeeAmount(fooPath))
	refundProbe, _ := dca.CancelOrder(cross(cur), probeID)
	eq(int64(199), refundProbe)

	println("[SCENARIO] 3. Creation fee is prepaid on top of the order input")
	aliceBefore := foo.BalanceOf(aliceAddr)
	aliceID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 1000, 5)
	eq(aliceBefore-5000-25, foo.BalanceOf(aliceAddr))
	eq(int64(1+25), dca.GetPendingCreationFeeAmount(fooPath))

	fund(cur, bobRealm, bobAddr, 1_000_000)
	testing.SetRealm(bobRealm)
	bobID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 2000, 5)
	eq(int64(1+25+50), dca.GetPendingCreationFeeAmount(fooPath))
	eq(int64(1+5000+25+10000+50), foo.BalanceOf(dca.Address()))
	// The cancelled probe order (1) was deleted; the index lists active orders.
	eq("2", dca.GetOrderIDsByOwner(aliceAddr, 0, 10))
	eq("2", dca.GetOrderIDsByOwner(aliceAddr, 1, 1))
	eq("", dca.GetOrderIDsByOwner(aliceAddr, 2, 10))
	eq("3", dca.GetOrderIDsByOwner(bobAddr, 0, 10))
	eq("2,3", dca.GetOrderIDsByGroup(groupID, 0, 10))

	println("[SCENARIO] 4. Two rounds execute, then Alice cancels")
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

	// Escrow holds only prepaid fees plus output rounding dust.
	eq(int64(76), foo.BalanceOf(dca.Address()))
	ok(bar.BalanceOf(dca.Address()) <= 5, "only rounding dust remains")

	println("[SCENARIO] 7. Fee withdrawal is admin-only and bounded")
	testing.SetRealm(aliceRealm)
	aborts(cur, "unauthorized", func() { dca.WithdrawCreationFee(cross(cur), fooPath, aliceAddr, 10) })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-014]", func() { dca.WithdrawCreationFee(cross(cur), fooPath, adminAddr, 77) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-013]", func() { dca.WithdrawCreationFee(cross(cur), fooPath, dca.Address(), 76) })
	adminFooBefore := foo.BalanceOf(adminAddr)
	dca.WithdrawCreationFee(cross(cur), fooPath, adminAddr, 76)
	eq(adminFooBefore+76, foo.BalanceOf(adminAddr))
	eq(int64(0), dca.GetPendingCreationFeeAmount(fooPath))
	eq(int64(0), foo.BalanceOf(dca.Address()))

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
// [SCENARIO] 1. Input validation
// [SCENARIO] 2. Admin-only configuration
// [INFO] config: creationFeeRate 50 minAmountPerExecution 100 maxExecutionCount 20
// [SCENARIO] 3b. The creation fee rounds up in favor of the protocol
// [SCENARIO] 3. Creation fee is prepaid on top of the order input
// [SCENARIO] 4. Two rounds execute, then Alice cancels
// [SCENARIO] 5. Bob's remaining rounds sell only his input
// [SCENARIO] 6. Cancelling a fully executed order completes it with no refund
// [SCENARIO] 7. Fee withdrawal is admin-only and bounded
// [SCENARIO] done
