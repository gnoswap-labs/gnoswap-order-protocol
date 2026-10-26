// PKGPATH: gno.land/r/demo/main

// DCA order - single order lifecycle: create, scheduled executions by a
// permissionless keeper, partial claim, completion, and final claim.

package main

import (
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
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)

	println("[SCENARIO] 1. Alice creates a 3-round DCA order selling 1000 FOO per minute")
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 3000)
	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 3)
	eq(uint64(1), orderID)
	eq(int64(7_000), foo.BalanceOf(aliceAddr))
	eq(int64(3_000), foo.BalanceOf(dca.Address()))

	groupID := fooPath + ":" + barPath + ":60:0"
	group := mustGroup(dca.GetGroup(groupID))
	eq(int64(0), group.NextExecutionTimestamp()%minute) // rounds run on minute boundaries
	eq(int64(1000), group.OrderAmount())
	eq(int64(1), group.ActiveOrderCount())
	// One log covers the order's three rounds.
	eq(int64(1), logCount(orderID))

	println("[SCENARIO] 2. Keeper executes round 1 at the group's first slot")
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	skipToSlot(groupID)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	testing.SetRealm(keeperRealm)

	in1, out1 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(1000), in1)
	ok(out1 > 0, "round 1 must produce output")
	eq(int64(2_000), foo.BalanceOf(dca.Address()))
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	// Executing releases nothing; the log waits for a claim.
	eq(int64(1), logCount(orderID))

	println("[SCENARIO] 3. Executing again before the interval reverts")
	aborts(cur, "[GNOSWAP-ORDER-DCA-010]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	})

	println("[SCENARIO] 4. Anyone can claim; output always goes to the owner")
	// Payouts round down; at most 1 unit per claim stays as dust.
	claimable1 := dca.GetClaimableAmount(orderID)
	ok(claimable1 <= out1 && out1-claimable1 <= 1, "claimable must be out1 minus at most 1 dust")

	claimed1 := dca.Claim(cross(cur), orderID)
	eq(claimable1, claimed1)
	eq(claimed1, bar.BalanceOf(aliceAddr))
	eq(int64(0), bar.BalanceOf(keeperAddr))
	eq(int64(0), dca.GetClaimableAmount(orderID))
	// Rounds 2 and 3 have not run, so the claim keeps the log of rounds 1-3.
	eq(int64(1), logCount(orderID))
	logs, err := dca.GetExecutionLogs(orderID, 10)
	ok(err == nil && len(logs) == 1, "the log of rounds 1-3 must remain")
	eq(uint64(1), logs[0].FirstRound())
	eq(uint64(3), logs[0].LastRound())
	eq(int64(1000), logs[0].AmountIn())

	println("[SCENARIO] 5. Rounds 2 and 3 run on schedule")
	testing.SkipHeights(minute / 5)

	_, out2 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	testing.SkipHeights(minute / 5)

	_, out3 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(0), foo.BalanceOf(dca.Address()))

	group = mustGroup(dca.GetGroup(groupID))
	eq(uint64(3), group.Round())
	eq(int64(0), group.OrderAmount())

	println("[SCENARIO] 6. A group without active order amount cannot execute")
	testing.SkipHeights(minute / 5)
	aborts(cur, "[GNOSWAP-ORDER-DCA-010]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	})

	println("[SCENARIO] 7. Final claim completes the order and deletes it")

	order := mustOrder(dca.GetOrder(orderID))
	eq(int64(1), logCount(orderID))
	println("[INFO] order:", order.ID(), order.ClaimedAmount().ToString(), order.DebtX128().ToString())

	claimable2 := dca.GetClaimableAmount(orderID)
	ok(claimable2 <= out1+out2+out3-claimed1 && out1+out2+out3-claimed1-claimable2 <= 2, "claimable must cover rounds 2-3 (<= 1 dust per claim)")
	testing.SetRealm(aliceRealm)

	claimed2 := dca.Claim(cross(cur), orderID)
	eq(claimable2, claimed2)
	eq(claimed1+claimed2, bar.BalanceOf(aliceAddr))
	eq(out1+out2+out3-claimed1-claimed2, bar.BalanceOf(dca.Address()))

	// The finished order's data is deleted; its final state is in the event.
	ok(!orderExists(orderID), "finished order must be deleted")
	eq("", joinIDs(dca.GetOrderIDsByOwner(aliceAddr, 0, 10)))

	// Only rounding dust (< 1 unit per claim) may remain in escrow.
	ok(bar.BalanceOf(dca.Address()) <= 2, "unexpected output left in escrow")

	println("[SCENARIO] 8. A deleted order cannot be claimed or cancelled again")
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() {
		dca.Claim(cross(cur), orderID)
	})
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() {
		dca.CancelOrder(cross(cur), orderID)
	})

	println("[SCENARIO] 9. A new order in an idle group runs at the next slot, not a stale one")
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 1000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 1000)
	dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1)
	ok(mustGroup(dca.GetGroup(groupID)).NextExecutionTimestamp() >= time.Now().Unix(), "an idle group must not run at a stale slot")
	skipToSlot(groupID)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	testing.SetRealm(keeperRealm)

	in4, _ := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(1000), in4)
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))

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

// logCount returns the number of an order's unreleased execution logs.
func logCount(orderID uint64) int64 {
	order, err := dca.GetOrder(orderID)
	if err != nil {
		panic(err.Error())
	}

	return order.ExecutionLogCount()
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
// [SCENARIO] 1. Alice creates a 3-round DCA order selling 1000 FOO per minute
// [INFO] group: {"id":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60","tokenIn":"gno.land/r/onbloc/foo.FOO","tokenOut":"gno.land/r/onbloc/bar.BAR","interval":"60","round":"0","rate":"1000","accX128":"0","nextExecutionAt":"1234568195","lastExecutedAt":"0","lastPoolPath":"","activeOrders":"1","totalAmountIn":"0","totalAmountOut":"0","executable":true}
// [SCENARIO] 2. Keeper executes round 1 immediately (new group)
// [SCENARIO] 3. Executing again before the interval reverts
// [SCENARIO] 4. Anyone can claim; output always goes to the owner
// [SCENARIO] 5. Rounds 2 and 3 run on schedule
// [SCENARIO] 6. A group without active order amount cannot execute
// [SCENARIO] 7. Final claim completes the order and deletes it
// [INFO] order: {"id":"1","owner":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","groupId":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60","tokenIn":"gno.land/r/onbloc/foo.FOO","tokenOut":"gno.land/r/onbloc/bar.BAR","interval":"60","amountPerExecution":"1000","totalExecutions":"3","executedRounds":"3","startRound":"0","endRound":"3","cancelRound":"0","accDebtX128":"339261519820175648072984483609472906821","claimedOut":"996","claimable":"1993","refundedIn":"0","feePaid":"0","status":"ACTIVE","createdAt":"1234568195","createdAtHeight":"184","finalizedAt":"0"}
// [SCENARIO] 8. A deleted order cannot be claimed or cancelled again
// [SCENARIO] 9. A new order in an idle group runs at the next slot, not a stale one
// [SCENARIO] done
