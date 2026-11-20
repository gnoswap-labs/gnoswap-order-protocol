// PKGPATH: gno.land/r/demo/main

// DCA order - single order lifecycle: create, scheduled executions by a
// granted keeper, partial claim, completion, and final claim. Rounds credit
// the whole swap output; each claim charges the order's snapshotted 15 bps
// execution fee on its cumulative gross output, keeps it pending, and the
// next round forwards it to protocol_fee.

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
	bps        int64  = 10_000
	feeRate    int64  = 15 // the default execution fee rate, snapshotted by the order
)

var t = &testing.T{}

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	poolAddr, _  = access.GetAddress(prbac.ROLE_POOL.String())
	pfAddr, _    = access.GetAddress(prbac.ROLE_PROTOCOL_FEE.String())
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
	groupID  = fooPath + ":" + barPath + ":60:0"
	orderID  uint64
	out1     int64
	out2     int64
	out3     int64
	claimed1 int64
	fee1     int64
)

func main(cur realm) {
	setup(cur)
	createOrder(cur)
	executeFirstRound(cur)
	rejectEarlyExecution(cur)
	claimForTheOwner(cur)
	runRemainingRounds(cur)
	rejectIdleGroup(cur)
	claimAndCompleteOrder(cur)
	rejectDeletedOrder(cur)
	restartIdleGroupAtNextSlot(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper by admin")

	setupPoolAndLiquidity(cur)
	println()
}

func createOrder(cur realm) {
	println("[SCENARIO] 1. Alice creates a 3-round DCA order selling 1000 FOO per minute")
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)
	info("Transfer 10000 FOO from admin to alice")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 3000)
	info("Approve 3000 FOO from alice to the DCA realm")

	orderID = dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 3)
	eq(uint64(1), orderID)
	eq(int64(7_000), foo.BalanceOf(aliceAddr))
	eq(int64(3_000), foo.BalanceOf(dca.Address()))

	group := mustGroup(dca.GetGroup(groupID))
	eq(int64(0), group.NextExecutionTimestamp()%minute) // rounds run on minute boundaries
	eq(int64(1000), group.OrderAmount())
	eq(int64(1), group.ActiveOrderCount())
	// One log covers the order's three rounds.
	eq(int64(1), logCount(orderID))

	order := mustOrder(dca.GetOrder(orderID))
	eq(feeRate, order.ExecutionFeeRate())

	info("CreateOrder by alice")
	detail("input", "FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds")
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, rounds %d-%d, deposit 3000 FOO, execution fee %d bps", orderID, order.StartRound()+1, order.EndRound(), order.ExecutionFeeRate()))
	detail("group", ufmt.Sprintf("orderAmount %d FOO, %d active order, next round at %d", group.OrderAmount(), group.ActiveOrderCount(), group.NextExecutionTimestamp()))
	detail("logs", ufmt.Sprintf("%d log covering rounds 1-3", logCount(orderID)))
	detail("balance", ufmt.Sprintf("alice %d FOO, escrow %d FOO", foo.BalanceOf(aliceAddr), foo.BalanceOf(dca.Address())))
	println()
}

func executeFirstRound(cur realm) {
	println("[SCENARIO] 2. Keeper executes round 1 at the group's first slot")
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	info("GetExecutableGroups before the slot: none")
	skipToSlot(groupID)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	info("GetExecutableGroups at the slot: FOO>BAR:60:0")
	testing.SetRealm(keeperRealm)

	var in1 int64

	in1, out1 = dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	eq(int64(1000), in1)
	ok(out1 > 0, "round 1 must produce output")
	eq(int64(2_000), foo.BalanceOf(dca.Address()))
	// The round charges no fee: the whole swap output stays in escrow for the order.
	eq(out1, bar.BalanceOf(dca.Address()))
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	// Executing releases nothing; the log waits for a claim.
	eq(int64(1), logCount(orderID))
	printRound("ExecuteGroup FOO>BAR:60:0 by keeper", in1, out1)
	println()
}

func rejectEarlyExecution(cur realm) {
	println("[SCENARIO] 3. Executing again before the interval reverts")
	info("ExecuteGroup FOO>BAR:60:0 by keeper (before the next slot)")
	aborts(cur, "[GNOSWAP-ORDER-DCA-009]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	})
	println()
}

func claimForTheOwner(cur realm) {
	println("[SCENARIO] 4. Anyone can claim; output net of the execution fee always goes to the owner")
	// The order's gross output rounds down by at most 1 unit of dust; the
	// claim pays it net of floor(gross * 15 / 10000).
	claimable1 := dca.GetClaimableAmount(orderID)
	ok(claimable1 == netOf(out1) || claimable1 == netOf(out1-1), "claimable must be out1 (minus at most 1 dust) net of the execution fee")

	// The claim pays the keeper nothing.
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	claimed1 = dca.Claim(cross(cur), orderID)
	eq(claimable1, claimed1)
	eq(claimed1, bar.BalanceOf(aliceAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(int64(0), dca.GetClaimableAmount(orderID))

	// The fee is charged on the claim's gross output and kept pending.
	order := mustOrder(dca.GetOrder(orderID))
	fee1 = int64(order.ExecutionFeeAmount().Uint64())
	gross1 := claimed1 + fee1
	ok(gross1 <= out1 && out1-gross1 <= 1, "gross payout must be out1 minus at most 1 dust")
	eq(feeOf(gross1), fee1)
	ok(fee1 > 0, "the claim must charge an execution fee")
	eq(claimed1, int64(order.ClaimedAmount().Uint64()))
	eq(fee1, dca.GetPendingExecutionFeeAmount(barPath))
	eq(out1-claimed1, bar.BalanceOf(dca.Address()))
	// Rounds 2 and 3 have not run, so the claim keeps the log of rounds 1-3.
	eq(int64(1), logCount(orderID))
	logs, err := dca.GetOrderExecutionLogs(orderID, 10)
	ok(err == nil && len(logs) == 1, "the log of rounds 1-3 must remain")
	eq(uint64(1), logs[0].FirstRound())
	eq(uint64(3), logs[0].LastRound())
	eq(int64(1000), logs[0].AmountIn())

	info(ufmt.Sprintf("Claim order #%d by keeper", orderID))
	detail("paid", ufmt.Sprintf("%d BAR to alice (claimable was %d BAR), keeper received nothing", claimed1, claimable1))
	detail("fee", ufmt.Sprintf("execution fee %d BAR at %d bps on %d BAR gross, pending %d BAR", fee1, feeRate, gross1, dca.GetPendingExecutionFeeAmount(barPath)))
	detail("logs", ufmt.Sprintf("rounds %d-%d, %d FOO per round", logs[0].FirstRound(), logs[0].LastRound(), logs[0].AmountIn()))
	println()
}

func runRemainingRounds(cur realm) {
	println("[SCENARIO] 5. Rounds 2 and 3 run on schedule")
	testing.SkipHeights(minute / 5)

	var in2, in3 int64

	// Round 2 forwards the fee the claim left pending to protocol_fee.
	pfBefore := bar.BalanceOf(pfAddr)
	in2, out2 = dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)

	eq(pfBefore+fee1, bar.BalanceOf(pfAddr))
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	eq(out1-claimed1-fee1+out2, bar.BalanceOf(dca.Address()))
	printRound("ExecuteGroup FOO>BAR:60:0 by keeper", in2, out2)

	testing.SkipHeights(minute / 5)

	in3, out3 = dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	eq(int64(0), foo.BalanceOf(dca.Address()))
	eq(pfBefore+fee1, bar.BalanceOf(pfAddr)) // nothing more was pending
	printRound("ExecuteGroup FOO>BAR:60:0 by keeper", in3, out3)

	group := mustGroup(dca.GetGroup(groupID))
	eq(uint64(3), group.Round())
	eq(int64(0), group.OrderAmount())
	info(ufmt.Sprintf("Group FOO>BAR:60:0 after round %d: orderAmount %d FOO", group.Round(), group.OrderAmount()))
	println()
}

func rejectIdleGroup(cur realm) {
	println("[SCENARIO] 6. A group without active order amount cannot execute")
	testing.SkipHeights(minute / 5)
	info("ExecuteGroup FOO>BAR:60:0 by keeper (no active order amount)")
	aborts(cur, "[GNOSWAP-ORDER-DCA-009]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	})
	println()
}

func claimAndCompleteOrder(cur realm) {
	println("[SCENARIO] 7. Final claim completes the order and deletes it")

	order := mustOrder(dca.GetOrder(orderID))
	eq(int64(1), logCount(orderID))
	info(ufmt.Sprintf("GetOrder #%d", order.ID()))
	detail("order", ufmt.Sprintf("claimed %s BAR, execution fee %s BAR, debtX128 %s", order.ClaimedAmount().ToString(), order.ExecutionFeeAmount().ToString(), order.DebtX128().ToString()))

	// The final claim's fee is the fee of the lifetime gross output less the
	// fee already charged, so the order pays exactly feeOf(lifetime gross).
	total := out1 + out2 + out3
	claimable2 := dca.GetClaimableAmount(orderID)
	ok(claimable2 > 0, "rounds 2-3 must be claimable")
	testing.SetRealm(aliceRealm)

	claimed2 := dca.Claim(cross(cur), orderID)
	eq(claimable2, claimed2)
	eq(claimed1+claimed2, bar.BalanceOf(aliceAddr))

	fee2 := dca.GetPendingExecutionFeeAmount(barPath)
	gross := claimed1 + claimed2 + fee1 + fee2
	ok(gross <= total && total-gross <= 2, "lifetime gross payout must cover rounds 1-3 (<= 1 dust per claim)")
	eq(feeOf(gross), fee1+fee2)
	eq(total-claimed1-claimed2-fee1, bar.BalanceOf(dca.Address()))

	// The finished order's data is deleted; its final state is in the event.
	ok(!orderExists(orderID), "finished order must be deleted")
	eq("", joinIDs(dca.GetOrderIDsByOwner(aliceAddr, 0, 10)))

	// Besides the pending fee, only rounding dust (< 1 unit per claim) may remain in escrow.
	ok(bar.BalanceOf(dca.Address())-fee2 <= 2, "unexpected output left in escrow")

	info(ufmt.Sprintf("Claim order #%d by alice", orderID))
	detail("paid", ufmt.Sprintf("%d BAR to alice, %d BAR claimed in total, completed and deleted", claimed2, claimed1+claimed2))
	detail("fee", ufmt.Sprintf("execution fee %d BAR (%d BAR in total on %d BAR gross), pending %d BAR", fee2, fee1+fee2, gross, fee2))
	detail("escrow", ufmt.Sprintf("%d FOO, %d BAR (%d BAR pending fee, %d BAR dust)", foo.BalanceOf(dca.Address()), bar.BalanceOf(dca.Address()), fee2, bar.BalanceOf(dca.Address())-fee2))
	println()
}

func rejectDeletedOrder(cur realm) {
	println("[SCENARIO] 8. A deleted order cannot be claimed or cancelled again")
	info(ufmt.Sprintf("Claim order #%d by alice (deleted)", orderID))
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() {
		dca.Claim(cross(cur), orderID)
	})
	info(ufmt.Sprintf("CancelOrder order #%d by alice (deleted)", orderID))
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() {
		dca.CancelOrder(cross(cur), orderID)
	})
	println()
}

func restartIdleGroupAtNextSlot(cur realm) {
	println("[SCENARIO] 9. A new order in an idle group runs at the next slot, not a stale one")
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 1000)
	info("Transfer 1000 FOO from admin to alice")
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 1000)
	info("Approve 1000 FOO from alice to the DCA realm")

	newOrderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1)
	next := mustGroup(dca.GetGroup(groupID)).NextExecutionTimestamp()
	now := time.Now().Unix()
	ok(next >= now, "an idle group must not run at a stale slot")
	info("CreateOrder by alice")
	detail("input", "FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 round")
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, next round at %d (now %d)", newOrderID, next, now))

	skipToSlot(groupID)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	testing.SetRealm(keeperRealm)

	pending := dca.GetPendingExecutionFeeAmount(barPath)
	pfBefore := bar.BalanceOf(pfAddr)
	in4, out4 := dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	eq(int64(1000), in4)
	// The round forwards the final claim's pending fee.
	eq(pfBefore+pending, bar.BalanceOf(pfAddr))
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	printRound("ExecuteGroup FOO>BAR:60:0 by keeper", in4, out4)
	println()
}

// printRound prints an executed round as an action block.
func printRound(title string, in int64, out int64) {
	group := mustGroup(dca.GetGroup(groupID))

	info(title)
	detail("round", ufmt.Sprintf("%d, sold %d FOO, orders receive %d BAR", group.Round(), in, out))
	detail("next", ufmt.Sprintf("orderAmount %d FOO, next round at %d", group.OrderAmount(), group.NextExecutionTimestamp()))
	detail("escrow", ufmt.Sprintf("%d FOO, %d BAR, pending execution fee %d BAR", foo.BalanceOf(dca.Address()), bar.BalanceOf(dca.Address()), dca.GetPendingExecutionFeeAmount(barPath)))
}

// feeOf is the execution fee of a gross output at the default rate.
func feeOf(gross int64) int64 { return gross * feeRate / bps }

// netOf is a gross output less its execution fee.
func netOf(gross int64) int64 { return gross - feeOf(gross) }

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
	info("CreatePool BAR/FOO fee 500 at tick 0 by admin")
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, pool.GetPoolPath(barPath, fooPath, fee500))
	dca.SetPairPriceLimit(cross(cur), fooPath, barPath, "1")
	dca.SetPairPriceLimit(cross(cur), barPath, fooPath, "1")
	// The loose limit sits far from every pool price: turn the deviation check off.
	dca.SetMaxPoolPriceDeviationRate(cross(cur), 0)
	foo.Transfer(cross(cur), lpAddr, 50_000_000)
	bar.Transfer(cross(cur), lpAddr, 50_000_000)
	info("Transfer 50000000 FOO and 50000000 BAR from admin to lp")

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
	info("Mint BAR/FOO fee 500 position by lp")
	detail("input", "ticks -10000 to 10000, 10000000 BAR and 10000000 FOO desired")
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper by admin
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin
// [INFO] Transfer 50000000 FOO and 50000000 BAR from admin to lp
// [INFO] Mint BAR/FOO fee 500 position by lp
//     input   : ticks -10000 to 10000, 10000000 BAR and 10000000 FOO desired
//
// [SCENARIO] 1. Alice creates a 3-round DCA order selling 1000 FOO per minute
// [INFO] Transfer 10000 FOO from admin to alice
// [INFO] Approve 3000 FOO from alice to the DCA realm
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, execution fee 15 bps
//     group   : orderAmount 1000 FOO, 1 active order, next round at 1234567920
//     logs    : 1 log covering rounds 1-3
//     balance : alice 7000 FOO, escrow 3000 FOO
//
// [SCENARIO] 2. Keeper executes round 1 at the group's first slot
// [INFO] GetExecutableGroups before the slot: none
// [INFO] GetExecutableGroups at the slot: FOO>BAR:60:0
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     round   : 1, sold 1000 FOO, orders receive 998 BAR
//     next    : orderAmount 1000 FOO, next round at 1234567980
//     escrow  : 2000 FOO, 998 BAR, pending execution fee 0 BAR
//
// [SCENARIO] 3. Executing again before the interval reverts
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper (before the next slot)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 4. Anyone can claim; output net of the execution fee always goes to the owner
// [INFO] Claim order #1 by keeper
//     paid    : 996 BAR to alice (claimable was 996 BAR), keeper received nothing
//     fee     : execution fee 1 BAR at 15 bps on 997 BAR gross, pending 1 BAR
//     logs    : rounds 1-3, 1000 FOO per round
//
// [SCENARIO] 5. Rounds 2 and 3 run on schedule
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     round   : 2, sold 1000 FOO, orders receive 998 BAR
//     next    : orderAmount 1000 FOO, next round at 1234568040
//     escrow  : 1000 FOO, 999 BAR, pending execution fee 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     round   : 3, sold 1000 FOO, orders receive 998 BAR
//     next    : orderAmount 0 FOO, next round at 1234568100
//     escrow  : 0 FOO, 1997 BAR, pending execution fee 0 BAR
// [INFO] Group FOO>BAR:60:0 after round 3: orderAmount 0 FOO
//
// [SCENARIO] 6. A group without active order amount cannot execute
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper (no active order amount)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// [SCENARIO] 7. Final claim completes the order and deletes it
// [INFO] GetOrder #1
//     order   : claimed 996 BAR, execution fee 1 BAR, debtX128 339261519820175648072984483609472906822
// [INFO] Claim order #1 by alice
//     paid    : 1993 BAR to alice, 2989 BAR claimed in total, completed and deleted
//     fee     : execution fee 3 BAR (4 BAR in total on 2993 BAR gross), pending 3 BAR
//     escrow  : 0 FOO, 4 BAR (3 BAR pending fee, 1 BAR dust)
//
// [SCENARIO] 8. A deleted order cannot be claimed or cancelled again
// [INFO] Claim order #1 by alice (deleted)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-006]"
// [INFO] CancelOrder order #1 by alice (deleted)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-006]"
//
// [SCENARIO] 9. A new order in an idle group runs at the next slot, not a stale one
// [INFO] Transfer 1000 FOO from admin to alice
// [INFO] Approve 1000 FOO from alice to the DCA realm
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 round
//     order   : #2 in FOO>BAR:60:0, next round at 1234568100 (now 1234568100)
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     round   : 4, sold 1000 FOO, orders receive 998 BAR
//     next    : orderAmount 0 FOO, next round at 1234568160
//     escrow  : 0 FOO, 999 BAR, pending execution fee 0 BAR
//
// [SCENARIO] done
