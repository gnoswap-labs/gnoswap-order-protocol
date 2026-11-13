// PKGPATH: gno.land/r/demo/main

// DCA order - multiple orders with different sizes and lengths share a group;
// joiners never share earlier rounds, finished orders stop selling, late
// keepers do not batch missed rounds. Rounds credit the whole swap output;
// each claim pays its pro-rata share less the order's execution fee, which
// stays pending until the next round of the output token forwards it.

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
	u256 "gno.land/p/gnoswap/uint256/v1"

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
	adminAddr, _       = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm         = testing.NewUserRealm(adminAddr)
	poolAddr, _        = access.GetAddress(prbac.ROLE_POOL.String())
	protocolFeeAddr, _ = access.GetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	lpAddr             = testutils.TestAddress("lp")
	lpRealm            = testing.NewUserRealm(lpAddr)
	aliceAddr          = testutils.TestAddress("alice")
	aliceRealm         = testing.NewUserRealm(aliceAddr)
	bobAddr            = testutils.TestAddress("bob")
	bobRealm           = testing.NewUserRealm(bobAddr)
	carolAddr          = testutils.TestAddress("carol")
	carolRealm         = testing.NewUserRealm(carolAddr)
	keeperAddr         = testutils.TestAddress("keeper")
	keeperRealm        = testing.NewUserRealm(keeperAddr)
	fooPath            = "gno.land/r/onbloc/foo.FOO"
	barPath            = "gno.land/r/onbloc/bar.BAR"
)

var (
	groupID = fooPath + ":" + barPath + ":60:0"
	hourID  = fooPath + ":" + barPath + ":3600:0"
	dayID   = fooPath + ":" + barPath + ":86400:0"

	aliceID, bobID, carolID      uint64
	out1, out2, out3, out4, out5 int64
	acc1, acc3, acc5             *u256.Uint
)

func main(cur realm) {
	setup(cur)
	runFirstRoundWithAliceAlone(cur)
	joinBobAndCarolAfterRoundOne(cur)
	runRoundsTwoAndThree(cur)
	runLateKeeperRounds(cur)
	claimProRataSplit(cur)
	pageExecutableGroups(cur)
	restartIdleGroup(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper by admin")

	setupPoolAndLiquidity(cur)

	fund(cur, aliceRealm, aliceAddr, 1000*3)
	fund(cur, bobRealm, bobAddr, 3000*2)
	fund(cur, carolRealm, carolAddr, 500*4)
	println()
}

func runFirstRoundWithAliceAlone(cur realm) {
	println("[SCENARIO] 1. Alice: 1000 x 3 rounds; round 1 runs with Alice alone")

	testing.SetRealm(aliceRealm)

	aliceID = createOrder(cur, "alice", minute, 1000, 3)

	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)

	_, out1 = executeGroup(cur, groupID)
	acc1 = accAdd(u256.Zero(), out1, 1000)

	println()
}

func joinBobAndCarolAfterRoundOne(cur realm) {
	println("[SCENARIO] 2. Bob (3000 x 2) and Carol (500 x 4) join after round 1")

	testing.SetRealm(bobRealm)

	bobID = createOrder(cur, "bob", minute, 3000, 2)

	testing.SetRealm(carolRealm)

	carolID = createOrder(cur, "carol", minute, 500, 4)

	// Joiners must not share round-1 output.
	eq(int64(0), dca.GetClaimableAmount(bobID))
	eq(int64(0), dca.GetClaimableAmount(carolID))
	info(ufmt.Sprintf("GetClaimableAmount: order #%d 0 BAR, order #%d 0 BAR (round 1 is not shared)", bobID, carolID))
	// Claiming nothing pays nothing and leaves the order unchanged;
	// none of Bob's rounds ran, so no log is released either.
	// Bob's 2 rounds and Carol's first 3 rounds each share one log.
	eq(int64(1), logCount(bobID))
	bobDebt := mustOrder(dca.GetOrder(bobID)).DebtX128().ToString()
	claim(cur, bobID, "carol", 0)
	eq(bobDebt, mustOrder(dca.GetOrder(bobID)).DebtX128().ToString())
	eq(int64(1), logCount(bobID))
	eq(int64(2), logCount(carolID))
	// Alice's log covers rounds 1-3, so it stays until round 3 runs.
	eq(int64(1), logCount(aliceID))
	info(ufmt.Sprintf("Execution logs: order #%d %d, order #%d %d, order #%d %d",
		aliceID, logCount(aliceID), bobID, logCount(bobID), carolID, logCount(carolID)))

	println()
}

func runRoundsTwoAndThree(cur realm) {
	println("[SCENARIO] 3. Rounds 2-3 sell 4500 each; Alice and Bob end after round 3")

	testing.SetRealm(keeperRealm)
	testing.SkipHeights(minute / 5)

	in2 := int64(0)
	in2, out2 = executeGroup(cur, groupID)
	eq(int64(4500), in2)
	testing.SkipHeights(minute / 5)

	in3 := int64(0)
	in3, out3 = executeGroup(cur, groupID)
	eq(int64(4500), in3)

	acc3 = accAdd(accAdd(acc1, out2, 4500), out3, 4500)

	println()
}

func runLateKeeperRounds(cur realm) {
	println("[SCENARIO] 4. Late keeper: one round per call, fixed cadence keeps")

	testing.SkipHeights(3*minute/5 + 6) // 3.5 minutes late
	info(ufmt.Sprintf("Clock at %d: the keeper is 3.5 minutes late", time.Now().Unix()))

	in4 := int64(0)
	in4, out4 = executeGroup(cur, groupID)
	eq(int64(500), in4)
	info("ExecuteGroup FOO>BAR:60:0 by keeper")
	detail("input", "expectedAmountIn 0, amountOutMin 0")
	aborts(cur, "[GNOSWAP-ORDER-DCA-009]", func() {
		dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	})
	testing.SkipHeights(6) // reach the next aligned slot

	in5 := int64(0)
	in5, out5 = executeGroup(cur, groupID)
	eq(int64(500), in5)

	acc5 = accAdd(accAdd(acc3, out4, 500), out5, 500)

	println()
}

func claimProRataSplit(cur realm) {
	println("[SCENARIO] 5. Claims match the per-round pro-rata split exactly, less each order's execution fee")

	// Each order snapshotted the default 15 bps at creation.
	for _, orderID := range []uint64{aliceID, bobID, carolID} {
		eq(executionFeeRate, mustOrder(dca.GetOrder(orderID)).ExecutionFeeRate())
	}

	grossAlice := owed(1000, acc3, u256.Zero())
	grossBob := owed(3000, acc3, acc1)
	grossCarol := owed(500, acc5, acc1)
	feeAlice, feeBob, feeCarol := feeOf(grossAlice), feeOf(grossBob), feeOf(grossCarol)
	expectAlice := grossAlice - feeAlice
	expectBob := grossBob - feeBob
	expectCarol := grossCarol - feeCarol

	eq(expectAlice, dca.GetClaimableAmount(aliceID))
	eq(expectBob, dca.GetClaimableAmount(bobID))
	eq(expectCarol, dca.GetClaimableAmount(carolID))

	claim(cur, aliceID, "keeper", expectAlice)
	claim(cur, bobID, "keeper", expectBob)
	claim(cur, carolID, "keeper", expectCarol)
	eq(expectAlice, bar.BalanceOf(aliceAddr))
	eq(expectBob, bar.BalanceOf(bobAddr))
	eq(expectCarol, bar.BalanceOf(carolAddr))

	// The payouts never call protocol_fee: their fees stay pending in escrow.
	fees := feeAlice + feeBob + feeCarol
	ok(fees > 0, "the payouts charge an execution fee")
	eq(fees, dca.GetPendingExecutionFeeAmount(barPath))
	eq(int64(0), bar.BalanceOf(protocolFeeAddr))

	totalOut := out1 + out2 + out3 + out4 + out5
	paid := expectAlice + expectBob + expectCarol
	dust := totalOut - paid - fees
	ok(dust >= 0, "paid more than received")
	ok(dust <= 3, "dust exceeds one unit per order")
	eq(totalOut-paid, bar.BalanceOf(dca.Address()))
	eq(int64(0), foo.BalanceOf(dca.Address()))
	info(ufmt.Sprintf("Rounds 1-5 credited %d, %d, %d, %d, %d BAR (%d BAR); owners were paid %d BAR, %d BAR execution fee pending, %d BAR dust stays in escrow",
		out1, out2, out3, out4, out5, totalOut, paid, fees, dust))

	println()
}

func pageExecutableGroups(cur realm) {
	println("[SCENARIO] 6. Executable group IDs page with a cursor, oldest due first")

	fund(cur, aliceRealm, aliceAddr, 2000)
	testing.SetRealm(aliceRealm)
	createOrder(cur, "alice", 3600, 1000, 1)
	createOrder(cur, "alice", 86400, 1000, 1)
	// The next hour comes before the next UTC midnight.
	skipToSlot(dayID)

	due := dueIDs(dca.GetExecutableGroups("", 10))
	eq(hourID+","+dayID, due)
	info("GetExecutableGroups from the start, count 10: " + labels(due))

	first := nextCursor(dca.GetExecutableGroups("", 1))
	eq(hourID, first[strings.Index(first, "|")+1:])
	info("GetExecutableGroups from the start, count 1: " + label(hourID))

	second := nextCursor(dca.GetExecutableGroups(first, 1))
	eq(dayID, second[strings.Index(second, "|")+1:])
	info("GetExecutableGroups after " + label(hourID) + ", count 1: " + label(dayID))

	eq("", dueIDs(dca.GetExecutableGroups(second, 1)))
	info("GetExecutableGroups after " + label(dayID) + ", count 1: none")
	// A group executed between pages does not shift the cursor.
	testing.SetRealm(keeperRealm)
	// The next FOO -> BAR round forwards the pending BAR execution fee.
	pending := dca.GetPendingExecutionFeeAmount(barPath)

	executeGroup(cur, hourID)
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	eq(pending, bar.BalanceOf(protocolFeeAddr))
	info(ufmt.Sprintf("Round 1 of %s forwarded the pending %d BAR execution fee to protocol_fee", label(hourID), pending))
	eq(dayID, dueIDs(dca.GetExecutableGroups(first, 10)))
	info("GetExecutableGroups after " + label(hourID) + ", count 10: " + label(dayID))

	_, err := dca.GetExecutableGroups("garbage", 1)
	ok(err != nil && strings.Contains(err.Error(), "[GNOSWAP-ORDER-DCA-015]"), "garbage cursor must fail")
	info("GetExecutableGroups after \"garbage\": error, " + err.Error())
	executeGroup(cur, dayID)

	println()
}

func restartIdleGroup(cur realm) {
	println("[SCENARIO] 7. Idle group restarts at its next slot for a new order")

	testing.SkipHeights(10 * minute / 5)
	fund(cur, aliceRealm, aliceAddr, 1000)
	testing.SetRealm(aliceRealm)
	createOrder(cur, "alice", minute, 1000, 1)
	skipToSlot(groupID)

	due := dueIDs(dca.GetExecutableGroups("", 10))
	eq(groupID, due)
	info("GetExecutableGroups from the start, count 10: " + labels(due))
	testing.SetRealm(keeperRealm)

	in6, _ := executeGroup(cur, groupID)
	eq(int64(1000), in6)

	println()
}

// createOrder creates a FOO -> BAR order at slot 0 as the current realm,
// owner, and prints it.
func createOrder(cur realm, owner string, interval int64, amountPerExecution int64, executionCount int64) uint64 {
	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, interval, 0, amountPerExecution, executionCount)
	order := mustOrder(dca.GetOrder(orderID))

	info("CreateOrder by " + owner)
	detail("input", ufmt.Sprintf("FOO -> BAR, interval %ds, slot offset 0, %d FOO per round, %d rounds", interval, amountPerExecution, executionCount))
	detail("order", ufmt.Sprintf("#%d in %s, rounds %d-%d, deposit %d FOO", orderID, label(order.GroupID()),
		order.StartRound()+1, order.EndRound(), amountPerExecution*executionCount))

	return orderID
}

// executeGroup runs a group's round as the keeper without a floor and
// prints the result.
func executeGroup(cur realm, gid string) (int64, int64) {
	in, out := dca.ExecuteGroup(cross(cur), gid, 0, 0, 0)
	group := mustGroup(dca.GetGroup(gid))

	info("ExecuteGroup " + label(gid) + " by keeper")
	detail("input", "expectedAmountIn 0, amountOutMin 0")
	detail("round", ufmt.Sprintf("%d, sold %d FOO, orders receive %d BAR before their execution fees, next round at %d", group.Round(), in, out, group.NextExecutionTimestamp()))

	return in, out
}

// claim claims an order as the current realm, caller, and checks the payout.
func claim(cur realm, orderID uint64, caller string, want int64) {
	paid := dca.Claim(cross(cur), orderID)
	eq(want, paid)
	info(ufmt.Sprintf("Claim order #%d by %s", orderID, caller))
	detail("paid", ufmt.Sprintf("%d BAR", paid))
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

// label shortens a group ID: FOO>BAR:<interval>:<slotOffset>.
func label(groupID string) string {
	parts := strings.Split(groupID, ":")
	if len(parts) != 4 {
		return groupID
	}

	return parts[0][strings.LastIndex(parts[0], ".")+1:] + ">" + parts[1][strings.LastIndex(parts[1], ".")+1:] + ":" + parts[2] + ":" + parts[3]
}

// labels shortens a comma-separated list of group IDs.
func labels(groupIDs string) string {
	if groupIDs == "" {
		return "none"
	}

	out := []string{}
	for _, groupID := range strings.Split(groupIDs, ",") {
		out = append(out, label(groupID))
	}

	return strings.Join(out, ", ")
}

func fund(cur realm, userRealm runtime.Realm, user address, amount int64) {
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), user, amount)
	testing.SetRealm(userRealm)
	foo.Approve(cross(cur), dca.Address(), amount)
}

var q128 = u256.Zero().Lsh(u256.One(), 128)

// executionFeeRate is the default execution fee rate, in bps.
const executionFeeRate int64 = 15

// feeOf is the execution fee of an order's first payout of gross output.
func feeOf(gross int64) int64 { return gross * executionFeeRate / 10000 }

func accAdd(acc *u256.Uint, out int64, rate int64) *u256.Uint {
	delta := u256.MulDiv(u256.NewUint(uint64(out)), q128, u256.NewUint(uint64(rate)))
	return u256.Zero().Add(acc, delta)
}

func owed(rate int64, endAcc *u256.Uint, debt *u256.Uint) int64 {
	diff := u256.Zero().Sub(endAcc, debt)
	return int64(u256.MulDiv(diff, u256.NewUint(uint64(rate)), q128).Uint64())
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

// nextCursor returns the schedule cursor of the last group of a page.
func nextCursor(groups []*pdca.Group, err error) string {
	if err != nil {
		panic(err.Error())
	}

	last := groups[len(groups)-1]

	return pdca.FormatScheduleCursor(last.NextExecutionTimestamp(), last.ID())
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
// [INFO] GrantRole DCAKeeperRole to keeper by admin
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin; lp mints a position of 10000000 BAR and 10000000 FOO in ticks [-10000, 10000]
//
// [SCENARIO] 1. Alice: 1000 x 3 rounds; round 1 runs with Alice alone
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 1, sold 1000 FOO, orders receive 998 BAR before their execution fees, next round at 1234567980
//
// [SCENARIO] 2. Bob (3000 x 2) and Carol (500 x 4) join after round 1
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 2-3, deposit 6000 FOO
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 4 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 2-5, deposit 2000 FOO
// [INFO] GetClaimableAmount: order #2 0 BAR, order #3 0 BAR (round 1 is not shared)
// [INFO] Claim order #2 by carol
//     paid    : 0 BAR
// [INFO] Execution logs: order #1 1, order #2 1, order #3 2
//
// [SCENARIO] 3. Rounds 2-3 sell 4500 each; Alice and Bob end after round 3
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 2, sold 4500 FOO, orders receive 4495 BAR before their execution fees, next round at 1234568040
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 3, sold 4500 FOO, orders receive 4494 BAR before their execution fees, next round at 1234568100
//
// [SCENARIO] 4. Late keeper: one round per call, fixed cadence keeps
// [INFO] Clock at 1234568250: the keeper is 3.5 minutes late
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 4, sold 500 FOO, orders receive 498 BAR before their execution fees, next round at 1234568280
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 5, sold 500 FOO, orders receive 498 BAR before their execution fees, next round at 1234568340
//
// [SCENARIO] 5. Claims match the per-round pro-rata split exactly, less each order's execution fee
// [INFO] Claim order #1 by keeper
//     paid    : 2991 BAR
// [INFO] Claim order #2 by keeper
//     paid    : 5984 BAR
// [INFO] Claim order #3 by keeper
//     paid    : 1992 BAR
// [INFO] Rounds 1-5 credited 998, 4495, 4494, 498, 498 BAR (10983 BAR); owners were paid 10967 BAR, 14 BAR execution fee pending, 2 BAR dust stays in escrow
//
// [SCENARIO] 6. Executable group IDs page with a cursor, oldest due first
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 3600s, slot offset 0, 1000 FOO per round, 1 rounds
//     order   : #4 in FOO>BAR:3600:0, rounds 1-1, deposit 1000 FOO
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 86400s, slot offset 0, 1000 FOO per round, 1 rounds
//     order   : #5 in FOO>BAR:86400:0, rounds 1-1, deposit 1000 FOO
// [INFO] GetExecutableGroups from the start, count 10: FOO>BAR:3600:0, FOO>BAR:86400:0
// [INFO] GetExecutableGroups from the start, count 1: FOO>BAR:3600:0
// [INFO] GetExecutableGroups after FOO>BAR:3600:0, count 1: FOO>BAR:86400:0
// [INFO] GetExecutableGroups after FOO>BAR:86400:0, count 1: none
// [INFO] ExecuteGroup FOO>BAR:3600:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 1, sold 1000 FOO, orders receive 998 BAR before their execution fees, next round at 1234573200
// [INFO] Round 1 of FOO>BAR:3600:0 forwarded the pending 14 BAR execution fee to protocol_fee
// [INFO] GetExecutableGroups after FOO>BAR:3600:0, count 10: FOO>BAR:86400:0
// [INFO] GetExecutableGroups after "garbage": error, [GNOSWAP-ORDER-DCA-015] invalid cursor || garbage
// [INFO] ExecuteGroup FOO>BAR:86400:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 1, sold 1000 FOO, orders receive 998 BAR before their execution fees, next round at 1234656000
//
// [SCENARIO] 7. Idle group restarts at its next slot for a new order
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds
//     order   : #6 in FOO>BAR:60:0, rounds 6-6, deposit 1000 FOO
// [INFO] GetExecutableGroups from the start, count 10: FOO>BAR:60:0
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 6, sold 1000 FOO, orders receive 997 BAR before their execution fees, next round at 1234570260
//
// [SCENARIO] done
