// PKGPATH: gno.land/r/demo/main

// DCA order - cancellation refunds, exact escrow of the order input,
// admin-only configuration, and input validation. A cancellation pays the
// order's output net of its snapshotted 15 bps execution fee and keeps the
// fee pending until the next round forwards it to protocol_fee.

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

const IntervalHourForTest int64 = 3600

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
	minute     int64  = 60
	bps        int64  = 10_000
	feeRate    int64  = 15 // the default execution fee rate, snapshotted by every order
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

var (
	groupID = fooPath + ":" + barPath + ":60:0"

	aliceID, bobID uint64
	out1, out2     int64
	bobOut         int64 // output of bob's own rounds 3-5
	aliceClaimed   int64
	aliceFee       int64
)

func main(cur realm) {
	setup(cur)
	validateInputs(cur)
	configureAsAdmin(cur)
	escrowInputs(cur)
	cancelAfterTwoRounds(cur)
	runBobsRounds(cur)
	cancelCompletedOrder(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper")

	setupPoolAndLiquidity(cur)
	info("CreatePool BAR/FOO fee 500 at tick 0 by admin")
	detail("mint", "lp adds 10000000 FOO and 10000000 BAR in ticks [-10000, 10000]")
	println()
}

func validateInputs(cur realm) {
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
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 30, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, 1800, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, 86400, 1000, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 86400, -3600, 1000, 3) })
	aborts(cur, "int64 multiplication overflow", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 9_000_000_000_000_000_000, 2) })
	eq(0, dca.GetGroups().Size())
	info("No group was created by the rejected orders")
	println()
}

func configureAsAdmin(cur realm) {
	println("[SCENARIO] 2. Admin-only configuration")
	aborts(cur, "unauthorized", func() { dca.SetMinExecutionGapRate(cross(cur), 2_500) })
	aborts(cur, "unauthorized", func() { dca.SetOrderLimits(cross(cur), 1, 100) })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetMinExecutionGapRate(cross(cur), 10_001) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetOrderLimits(cross(cur), 0, 100) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-011]", func() { dca.SetOrderLimits(cross(cur), 1, 10_001) })
	dca.SetOrderLimits(cross(cur), 100, 20)
	config := dca.GetConfig()
	eq(int64(5_000), config.MinExecutionGapRate()) // unchanged by the rejected calls
	eq(int64(100), config.MinAmountPerExecution())
	eq(int64(20), config.MaxExecutionCount())
	info("SetOrderLimits by admin")
	detail("input", "minAmountPerExecution 100, maxExecutionCount 20")
	detail("config", ufmt.Sprintf("minExecutionGapRate %d bps, minAmountPerExecution %d, maxExecutionCount %d",
		config.MinExecutionGapRate(), config.MinAmountPerExecution(), config.MaxExecutionCount()))

	testing.SetRealm(aliceRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-004]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 99, 3) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-005]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 21) })
	println()
}

func escrowInputs(cur realm) {
	println("[SCENARIO] 3. Orders escrow exactly their input")

	aliceBefore := foo.BalanceOf(aliceAddr)
	aliceID = dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 5)
	printCreateOrder("alice", aliceID, 1000, 5)

	eq(aliceBefore-5000, foo.BalanceOf(aliceAddr))

	fund(cur, bobRealm, bobAddr, 1_000_000)
	testing.SetRealm(bobRealm)

	bobID = dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 2000, 5)
	printCreateOrder("bob", bobID, 2000, 5)
	eq(int64(5000+10000), foo.BalanceOf(dca.Address()))
	eq("1", joinIDs(dca.GetOrderIDsByOwner(aliceAddr, 0, 10)))
	eq("", joinIDs(dca.GetOrderIDsByOwner(aliceAddr, 1, 10)))
	eq("2", joinIDs(dca.GetOrderIDsByOwner(bobAddr, 0, 10)))
	eq("1,2", joinIDs(dca.GetOrderIDsByGroup(groupID, 0, 10)))
	info("Order IDs")
	detail("owner", "alice: ["+joinIDs(dca.GetOrderIDsByOwner(aliceAddr, 0, 10))+"], bob: ["+joinIDs(dca.GetOrderIDsByOwner(bobAddr, 0, 10))+"]")
	detail("group", "FOO>BAR:60:0: ["+joinIDs(dca.GetOrderIDsByGroup(groupID, 0, 10))+"]")
	println()
}

func cancelAfterTwoRounds(cur realm) {
	println("[SCENARIO] 4. Two rounds execute, then Alice cancels")
	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)
	// A floor quoted for a different input reverts before any state change,
	// so the keeper quotes the 3000 round again.
	// (A failing floor is not exercised here: filetest revive keeps the
	// partial state of a call that aborts mid-swap, which a chain reverts.)
	aborts(cur, "[GNOSWAP-ORDER-DCA-022]", func() { dca.ExecuteGroup(cross(cur), groupID, 2000, 1940, 0) })

	var in1 int64

	in1, out1 = executeGroup(cur, 3000, 2910)
	ok(out1 >= 2910, "quoted floor must hold")
	eq(int64(3000), in1)
	testing.SkipHeights(minute / 5)

	_, out2 = executeGroup(cur, 0, 0)

	testing.SetRealm(bobRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-007]", func() { dca.CancelOrder(cross(cur), aliceID) })

	testing.SetRealm(aliceRealm)

	aliceFooBefore := foo.BalanceOf(aliceAddr)
	expectedAliceOut := dca.GetClaimableAmount(aliceID)
	eq(feeRate, mustOrder(dca.GetOrder(aliceID)).ExecutionFeeRate())
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
	refund, claimed := dca.CancelOrder(cross(cur), aliceID)
	eq(int64(3*1000), refund)
	eq(expectedAliceOut, claimed)
	// The cancellation keeps alice's execution fee pending.
	aliceFee = dca.GetPendingExecutionFeeAmount(barPath)
	aliceGross := claimed + aliceFee
	ok(aliceGross*3 <= out1+out2 && out1+out2-aliceGross*3 <= 3*2, "alice owns one third of rounds 1-2")
	eq(feeOf(aliceGross), aliceFee)
	ok(aliceFee > 0, "the cancellation must charge an execution fee")

	aliceClaimed = claimed

	eq(aliceFooBefore+3000, foo.BalanceOf(aliceAddr))
	eq(claimed, bar.BalanceOf(aliceAddr))
	ok(!orderExists(aliceID), "cancelled orders are deleted")
	eq(int64(2000), mustGroup(dca.GetGroup(groupID)).OrderAmount()) // group order amount drops to bob only
	printCancelOrder("alice", aliceID, refund, claimed, aliceFee)
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() { dca.CancelOrder(cross(cur), aliceID) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-006]", func() { dca.Claim(cross(cur), aliceID) })
	println()
}

func runBobsRounds(cur realm) {
	println("[SCENARIO] 5. Bob's remaining rounds sell only his input")
	testing.SetRealm(keeperRealm)

	for i := 0; i < 3; i++ {
		testing.SkipHeights(minute / 5)

		in, out := executeGroup(cur, 0, 0)
		eq(int64(2000), in)

		bobOut += out
		// Round 3 forwards alice's pending fee; nothing stays pending.
		eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))
		// A second executor learns the round already ran.
		aborts(cur, "[GNOSWAP-ORDER-DCA-009]", func() { dca.ExecuteGroup(cross(cur), groupID, 1234, 1, 0) })
	}

	eq(int64(0), mustGroup(dca.GetGroup(groupID)).OrderAmount()) // group idle after bob's last round
	info("The group is idle: orderAmount 0")
	println()
}

func cancelCompletedOrder(cur realm) {
	println("[SCENARIO] 6. Cancelling a fully executed order completes it with no refund")
	testing.SetRealm(bobRealm)

	bobRefund, bobClaimed := dca.CancelOrder(cross(cur), bobID)
	eq(int64(0), bobRefund)
	ok(bobClaimed > 0, "bob receives output")
	ok(!orderExists(bobID), "completed orders are deleted")

	// Bob owns two thirds of rounds 1-2 and all of rounds 3-5; his single
	// payout is charged the fee of that gross output.
	bobFee := dca.GetPendingExecutionFeeAmount(barPath)
	bobGross := bobClaimed + bobFee
	bobShare := (out1+out2)*2/3 + bobOut
	ok(bobGross <= bobShare+1 && bobShare-bobGross <= 5, "bob owns two thirds of rounds 1-2 and rounds 3-5")
	eq(feeOf(bobGross), bobFee)
	printCancelOrder("bob", bobID, bobRefund, bobClaimed, bobFee)

	// Every input was sold or refunded; only bob's pending fee and output
	// rounding dust remain.
	eq(int64(0), foo.BalanceOf(dca.Address()))
	// Alice's fee was forwarded by round 3; bob's stays pending.
	eq(out1+out2+bobOut-aliceClaimed-aliceFee-bobClaimed, bar.BalanceOf(dca.Address()))
	dust := bar.BalanceOf(dca.Address()) - bobFee
	ok(dust >= 0 && dust <= 5, "only rounding dust remains besides the pending fee")
	info("Escrow after every order")
	detail("escrow", ufmt.Sprintf("%d FOO, %d BAR: %d BAR pending execution fee, %d BAR rounding dust",
		foo.BalanceOf(dca.Address()), bar.BalanceOf(dca.Address()), bobFee, dust))
	println()
}

// executeGroup runs the group's next round as the keeper and prints it.
func executeGroup(cur realm, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	in, out := dca.ExecuteGroup(cross(cur), groupID, expectedAmountIn, amountOutMin, 0)
	group := mustGroup(dca.GetGroup(groupID))

	info("ExecuteGroup FOO>BAR:60:0 by keeper")
	detail("input", ufmt.Sprintf("expectedAmountIn %d, amountOutMin %d", expectedAmountIn, amountOutMin))
	detail("round", ufmt.Sprintf("%d, sold %d FOO, orders receive %d BAR, next round at %d", group.Round(), in, out, group.NextExecutionTimestamp()))

	return in, out
}

func printCreateOrder(owner string, orderID uint64, amountPerExecution int64, executionCount int64) {
	order := mustOrder(dca.GetOrder(orderID))

	info("CreateOrder by " + owner)
	detail("input", ufmt.Sprintf("FOO -> BAR, interval 60s, slot offset 0, %d FOO per round, %d rounds", amountPerExecution, executionCount))
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, rounds %d-%d, deposit %d FOO, escrow %d FOO",
		orderID, order.StartRound()+1, order.EndRound(), amountPerExecution*executionCount, foo.BalanceOf(dca.Address())))
}

func printCancelOrder(owner string, orderID uint64, refund int64, claimed int64, fee int64) {
	info(ufmt.Sprintf("CancelOrder order #%d by %s", orderID, owner))
	detail("refund", ufmt.Sprintf("%d FOO", refund))
	detail("paid", ufmt.Sprintf("%d BAR to %s, execution fee %d BAR at %d bps pending, order deleted", claimed, owner, fee, feeRate))
}

// feeOf is the execution fee of a gross output at the default rate.
func feeOf(gross int64) int64 { return gross * feeRate / bps }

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
//
// [SCENARIO] 1. Input validation
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-002]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-001]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-005]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-005]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [EXPECT] reverted with "int64 multiplication overflow"
// [INFO] No group was created by the rejected orders
//
// [SCENARIO] 2. Admin-only configuration
// [EXPECT] reverted with "unauthorized"
// [EXPECT] reverted with "unauthorized"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-011]"
// [INFO] SetOrderLimits by admin
//     input   : minAmountPerExecution 100, maxExecutionCount 20
//     config  : minExecutionGapRate 5000 bps, minAmountPerExecution 100, maxExecutionCount 20
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-005]"
//
// [SCENARIO] 3. Orders escrow exactly their input
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 5 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-5, deposit 5000 FOO, escrow 5000 FOO
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 5 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 1-5, deposit 10000 FOO, escrow 15000 FOO
// [INFO] Order IDs
//     owner   : alice: [1], bob: [2]
//     group   : FOO>BAR:60:0: [1,2]
//
// [SCENARIO] 4. Two rounds execute, then Alice cancels
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-022]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 3000, amountOutMin 2910
//     round   : 1, sold 3000 FOO, orders receive 2997 BAR, next round at 1234567980
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 2, sold 3000 FOO, orders receive 2996 BAR, next round at 1234568040
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-007]"
// [INFO] CancelOrder order #1 by alice
//     refund  : 3000 FOO
//     paid    : 1995 BAR to alice, execution fee 2 BAR at 15 bps pending, order deleted
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-006]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-006]"
//
// [SCENARIO] 5. Bob's remaining rounds sell only his input
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 3, sold 2000 FOO, orders receive 1997 BAR, next round at 1234568100
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 4, sold 2000 FOO, orders receive 1997 BAR, next round at 1234568160
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 5, sold 2000 FOO, orders receive 1997 BAR, next round at 1234568220
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
// [INFO] The group is idle: orderAmount 0
//
// [SCENARIO] 6. Cancelling a fully executed order completes it with no refund
// [INFO] CancelOrder order #2 by bob
//     refund  : 0 FOO
//     paid    : 9972 BAR to bob, execution fee 14 BAR at 15 bps pending, order deleted
// [INFO] Escrow after every order
//     escrow  : 0 FOO, 15 BAR: 14 BAR pending execution fee, 1 BAR rounding dust
//
// [SCENARIO] done
