// PKGPATH: gno.land/r/demo/main

// DCA order - halt through gno.land/r/gnoswap/order/halt: execute and
// withdraw are halted independently, for DCA, for another target, or for
// every target.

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
	"gno.land/r/gnoswap/order/halt"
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

	orderID, safeID, withdrawHaltID uint64
)

func main(cur realm) {
	setup(cur)
	haltExecute(cur)
	withdrawDuringExecuteHalt(cur)
	haltAnotherTarget(cur)
	haltWithdrawForEveryTarget(cur)
	manageHaltsAsAdmin(cur)
	resumeWithdrawals(cur)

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

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), aliceAddr, 10_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 10_000)
	orderID = createOrder(cur, 1000, 4)

	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)
	executeGroup(cur)
	println()
}

func haltExecute(cur realm) {
	println("[SCENARIO] 1. Execute halt blocks execution and new orders")
	testing.SetRealm(adminRealm)
	setHalted(cur, halt.TargetDCA, halt.OperationExecute, true)
	ok(halt.IsHalted(halt.TargetDCA, halt.OperationExecute), "execute halted")
	eq(`{"execute":true,"withdraw":false}`, halt.GetHaltedJSON(halt.TargetDCA))
	testing.SkipHeights(minute / 5)

	// Halted groups are not listed, so keepers do not send doomed rounds.
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	ok(strings.Contains(dca.GetExecutionQuote(groupID), `"executable":false`), "halted group not executable")
	info("GetExecutableGroups lists no group and the quote reports executable false")
	testing.SetRealm(keeperRealm)
	aborts(cur, "operation halted", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	testing.SetRealm(aliceRealm)
	aborts(cur, "operation(execute)", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 2) })
	testing.SetRealm(keeperRealm)
	println()
}

func withdrawDuringExecuteHalt(cur realm) {
	println("[SCENARIO] 2. Claim and cancel still work")

	claimed := dca.Claim(cross(cur), orderID)
	ok(claimed > 0, "claim during execute halt")
	info(ufmt.Sprintf("Claim order #%d by keeper", orderID))
	detail("paid", ufmt.Sprintf("%d BAR to alice", claimed))
	testing.SetRealm(aliceRealm)

	refund, paid := dca.CancelOrder(cross(cur), orderID)
	eq(int64(3000), refund)
	eq(int64(9000), foo.BalanceOf(aliceAddr))
	printCancelOrder(orderID, refund, paid)
	println()
}

func haltAnotherTarget(cur realm) {
	println("[SCENARIO] 3. Halting another target does not affect DCA")
	testing.SetRealm(adminRealm)
	setHalted(cur, halt.TargetDCA, halt.OperationExecute, false)
	testing.SetRealm(aliceRealm)

	safeID = createOrder(cur, 1000, 2)

	testing.SetRealm(adminRealm)
	setHalted(cur, halt.TargetLimit, halt.OperationExecute, true)
	setHalted(cur, halt.TargetLimit, halt.OperationWithdraw, true)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	info("GetExecutableGroups still lists FOO>BAR:60:0")
	testing.SetRealm(aliceRealm)

	limitProbeID := createOrder(cur, 1000, 1)
	limitProbeRefund, paid := dca.CancelOrder(cross(cur), limitProbeID)
	eq(int64(1000), limitProbeRefund)
	printCancelOrder(limitProbeID, limitProbeRefund, paid)
	testing.SetRealm(adminRealm)
	setHalted(cur, halt.TargetLimit, halt.OperationExecute, false)
	setHalted(cur, halt.TargetLimit, halt.OperationWithdraw, false)
	println()
}

func haltWithdrawForEveryTarget(cur realm) {
	println("[SCENARIO] 4. Withdraw halt for every target blocks withdrawals and execution, not new orders")
	testing.SetRealm(adminRealm)
	setHalted(cur, halt.TargetAll, halt.OperationWithdraw, true)
	testing.SetRealm(aliceRealm)

	withdrawHaltID = createOrder(cur, 1000, 2)
	aborts(cur, "operation(withdraw)", func() { dca.CancelOrder(cross(cur), withdrawHaltID) })
	aborts(cur, "operation(withdraw)", func() { dca.CancelOrder(cross(cur), safeID) })
	aborts(cur, "operation(withdraw)", func() { dca.Claim(cross(cur), safeID) })
	aborts(cur, "operation(withdraw)", func() { dca.ClaimGroupOrders(cross(cur), groupID, 0, 10) })
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	ok(strings.Contains(dca.GetExecutionQuote(groupID), `"executable":false`), "withdraw-halted group not executable")
	info("GetExecutableGroups lists no group and the quote reports executable false")
	testing.SetRealm(keeperRealm)

	groupBefore, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	orderBefore, err := dca.GetOrder(withdrawHaltID)
	if err != nil {
		panic(err.Error())
	}

	roundBefore := groupBefore.Round()
	orderAmountBefore := groupBefore.OrderAmount()
	orderLogsBefore := orderBefore.ExecutionLogCount()
	claimableBefore := dca.GetClaimableAmount(withdrawHaltID)
	aliceFooBefore, aliceBarBefore := foo.BalanceOf(aliceAddr), bar.BalanceOf(aliceAddr)
	dcaFooBefore, dcaBarBefore := foo.BalanceOf(dca.Address()), bar.BalanceOf(dca.Address())
	poolFooBefore, poolBarBefore := foo.BalanceOf(poolAddr), bar.BalanceOf(poolAddr)

	aborts(cur, "operation(withdraw)", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })

	groupAfter, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	orderAfter, err := dca.GetOrder(withdrawHaltID)
	if err != nil {
		panic(err.Error())
	}

	eq(roundBefore, groupAfter.Round())
	eq(orderAmountBefore, groupAfter.OrderAmount())
	eq(orderLogsBefore, orderAfter.ExecutionLogCount())
	eq(claimableBefore, dca.GetClaimableAmount(withdrawHaltID))
	eq(aliceFooBefore, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore, bar.BalanceOf(aliceAddr))
	eq(dcaFooBefore, foo.BalanceOf(dca.Address()))
	eq(dcaBarBefore, bar.BalanceOf(dca.Address()))
	eq(poolFooBefore, foo.BalanceOf(poolAddr))
	eq(poolBarBefore, bar.BalanceOf(poolAddr))
	println()
}

func manageHaltsAsAdmin(cur realm) {
	println("[SCENARIO] 5. Only admin may halt or add targets; unknown targets and operations are rejected")
	testing.SetRealm(aliceRealm)
	aborts(cur, "unauthorized", func() { halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false) })
	aborts(cur, "unauthorized", func() { halt.AddTarget(cross(cur), "keeper") })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-HALT-002]", func() { halt.SetHalted(cross(cur), "keeper", halt.OperationExecute, true) })
	aborts(cur, "[GNOSWAP-ORDER-HALT-001]", func() { halt.SetHalted(cross(cur), halt.TargetDCA, "order", true) })
	halt.AddTarget(cross(cur), "keeper")
	info("AddTarget keeper by admin")
	setHalted(cur, "keeper", halt.OperationExecute, true)
	ok(halt.IsHalted("keeper", halt.OperationExecute), "added target halted")
	setHalted(cur, "keeper", halt.OperationExecute, false)
	println()
}

func resumeWithdrawals(cur realm) {
	println("[SCENARIO] 6. Execution and withdrawals resume after the halt is lifted")
	testing.SetRealm(adminRealm)
	setHalted(cur, halt.TargetAll, halt.OperationWithdraw, false)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	info("GetExecutableGroups lists FOO>BAR:60:0 again")
	testing.SetRealm(keeperRealm)

	executedAmountIn, _ := executeGroup(cur)
	eq(int64(2000), executedAmountIn)
	testing.SetRealm(aliceRealm)

	safeRefund, paid := dca.CancelOrder(cross(cur), safeID)
	eq(int64(1000), safeRefund)
	printCancelOrder(safeID, safeRefund, paid)

	withdrawHaltRefund, paid := dca.CancelOrder(cross(cur), withdrawHaltID)
	eq(int64(1000), withdrawHaltRefund)
	printCancelOrder(withdrawHaltID, withdrawHaltRefund, paid)
	println()
}

// setHalted, called as admin, switches a halt and prints the target's switches.
func setHalted(cur realm, target string, operation string, halted bool) {
	halt.SetHalted(cross(cur), target, operation, halted)
	info(ufmt.Sprintf("SetHalted %s/%s %t by admin", target, operation, halted))
	detail(target, halt.GetHaltedJSON(target))
}

// createOrder, called as alice, creates a FOO -> BAR 60s order and prints it.
func createOrder(cur realm, amountPerExecution int64, executionCount int64) uint64 {
	id := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, amountPerExecution, executionCount)
	order, _ := dca.GetOrder(id)

	info("CreateOrder by alice")
	detail("input", ufmt.Sprintf("FOO -> BAR, interval 60s, slot offset 0, %d FOO per round, %d rounds", amountPerExecution, executionCount))
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, rounds %d-%d, deposit %d FOO",
		id, order.StartRound()+1, order.EndRound(), amountPerExecution*executionCount))

	return id
}

// executeGroup runs the group's next round as the keeper and prints it.
func executeGroup(cur realm) (int64, int64) {
	in, out := dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	group, _ := dca.GetGroup(groupID)

	info("ExecuteGroup FOO>BAR:60:0 by keeper")
	detail("input", "expectedAmountIn 0, amountOutMin 0")
	detail("round", ufmt.Sprintf("%d, sold %d FOO, orders receive %d BAR, next round at %d", group.Round(), in, out, group.NextExecutionTimestamp()))

	return in, out
}

func printCancelOrder(orderID uint64, refund int64, paid int64) {
	info(ufmt.Sprintf("CancelOrder order #%d by alice", orderID))
	detail("refund", ufmt.Sprintf("%d FOO", refund))
	detail("paid", ufmt.Sprintf("%d BAR to alice, order deleted", paid))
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
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 4 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-4, deposit 4000 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 1, sold 1000 FOO, orders receive 998 BAR, next round at 1234567980
//
// [SCENARIO] 1. Execute halt blocks execution and new orders
// [INFO] SetHalted dca/execute true by admin
//     dca     : {"execute":true,"withdraw":false}
// [INFO] GetExecutableGroups lists no group and the quote reports executable false
// [EXPECT] reverted with "operation halted"
// [EXPECT] reverted with "operation(execute)"
//
// [SCENARIO] 2. Claim and cancel still work
// [INFO] Claim order #1 by keeper
//     paid    : 996 BAR to alice
// [INFO] CancelOrder order #1 by alice
//     refund  : 3000 FOO
//     paid    : 0 BAR to alice, order deleted
//
// [SCENARIO] 3. Halting another target does not affect DCA
// [INFO] SetHalted dca/execute false by admin
//     dca     : {"execute":false,"withdraw":false}
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 2-3, deposit 2000 FOO
// [INFO] SetHalted limit/execute true by admin
//     limit   : {"execute":true,"withdraw":false}
// [INFO] SetHalted limit/withdraw true by admin
//     limit   : {"execute":true,"withdraw":true}
// [INFO] GetExecutableGroups still lists FOO>BAR:60:0
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 2-2, deposit 1000 FOO
// [INFO] CancelOrder order #3 by alice
//     refund  : 1000 FOO
//     paid    : 0 BAR to alice, order deleted
// [INFO] SetHalted limit/execute false by admin
//     limit   : {"execute":false,"withdraw":true}
// [INFO] SetHalted limit/withdraw false by admin
//     limit   : {"execute":false,"withdraw":false}
//
// [SCENARIO] 4. Withdraw halt for every target blocks withdrawals and execution, not new orders
// [INFO] SetHalted all/withdraw true by admin
//     all     : {"execute":false,"withdraw":true}
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #4 in FOO>BAR:60:0, rounds 2-3, deposit 2000 FOO
// [EXPECT] reverted with "operation(withdraw)"
// [EXPECT] reverted with "operation(withdraw)"
// [EXPECT] reverted with "operation(withdraw)"
// [EXPECT] reverted with "operation(withdraw)"
// [INFO] GetExecutableGroups lists no group and the quote reports executable false
// [EXPECT] reverted with "operation(withdraw)"
//
// [SCENARIO] 5. Only admin may halt or add targets; unknown targets and operations are rejected
// [EXPECT] reverted with "unauthorized"
// [EXPECT] reverted with "unauthorized"
// [EXPECT] reverted with "[GNOSWAP-ORDER-HALT-002]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-HALT-001]"
// [INFO] AddTarget keeper by admin
// [INFO] SetHalted keeper/execute true by admin
//     keeper  : {"execute":true,"withdraw":true}
// [INFO] SetHalted keeper/execute false by admin
//     keeper  : {"execute":false,"withdraw":true}
//
// [SCENARIO] 6. Execution and withdrawals resume after the halt is lifted
// [INFO] SetHalted all/withdraw false by admin
//     all     : {"execute":false,"withdraw":false}
// [INFO] GetExecutableGroups lists FOO>BAR:60:0 again
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 2, sold 2000 FOO, orders receive 1998 BAR, next round at 1234568040
// [INFO] CancelOrder order #2 by alice
//     refund  : 1000 FOO
//     paid    : 997 BAR to alice, order deleted
// [INFO] CancelOrder order #4 by alice
//     refund  : 1000 FOO
//     paid    : 997 BAR to alice, order deleted
//
// [SCENARIO] done
