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
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/halt"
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
	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 4)

	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	println("[SCENARIO] 1. Execute halt blocks execution and new orders")
	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, true)
	ok(halt.IsHalted(halt.TargetDCA, halt.OperationExecute), "execute halted")
	eq(`{"execute":true,"withdraw":false}`, halt.GetHaltedJSON(halt.TargetDCA))
	testing.SkipHeights(minute / 5)

	// Halted groups are not listed, so keepers do not send doomed rounds.
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	ok(strings.Contains(dca.GetExecutionQuote(groupID), `"executable":false`), "halted group not executable")
	testing.SetRealm(keeperRealm)
	aborts(cur, "operation halted", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	testing.SetRealm(aliceRealm)
	aborts(cur, "operation(execute)", func() { dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 2) })
	testing.SetRealm(keeperRealm)

	println("[SCENARIO] 2. Claim and cancel still work")

	claimed := dca.Claim(cross(cur), orderID)
	ok(claimed > 0, "claim during execute halt")
	testing.SetRealm(aliceRealm)

	refund, _ := dca.CancelOrder(cross(cur), orderID)
	eq(int64(3000), refund)
	eq(int64(9000), foo.BalanceOf(aliceAddr))

	println("[SCENARIO] 3. Halting another target does not affect DCA")
	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, false)
	testing.SetRealm(aliceRealm)

	safeID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 2)

	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	testing.SetRealm(aliceRealm)

	limitProbeID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1)
	limitProbeRefund, _ := dca.CancelOrder(cross(cur), limitProbeID)
	eq(int64(1000), limitProbeRefund)
	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)

	println("[SCENARIO] 4. Withdraw halt for every target blocks withdrawals and execution, not new orders")
	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, true)
	testing.SetRealm(aliceRealm)

	withdrawHaltID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 2)
	aborts(cur, "operation(withdraw)", func() { dca.CancelOrder(cross(cur), withdrawHaltID) })
	aborts(cur, "operation(withdraw)", func() { dca.CancelOrder(cross(cur), safeID) })
	aborts(cur, "operation(withdraw)", func() { dca.Claim(cross(cur), safeID) })
	aborts(cur, "operation(withdraw)", func() { dca.ClaimGroupOrders(cross(cur), groupID, 0, 10) })
	testing.SetRealm(adminRealm)
	// Owners cannot cancel now, so their escrow is not sold either.
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	testing.SetRealm(keeperRealm)
	aborts(cur, "operation(withdraw)", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })

	println("[SCENARIO] 5. Only admin may halt or add targets; unknown targets and operations are rejected")
	testing.SetRealm(aliceRealm)
	aborts(cur, "unauthorized", func() { halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false) })
	aborts(cur, "unauthorized", func() { halt.AddTarget(cross(cur), "keeper") })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-HALT-002]", func() { halt.SetHalted(cross(cur), "keeper", halt.OperationExecute, true) })
	aborts(cur, "[GNOSWAP-ORDER-HALT-001]", func() { halt.SetHalted(cross(cur), halt.TargetDCA, "order", true) })
	halt.AddTarget(cross(cur), "keeper")
	halt.SetHalted(cross(cur), "keeper", halt.OperationExecute, true)
	ok(halt.IsHalted("keeper", halt.OperationExecute), "added target halted")
	halt.SetHalted(cross(cur), "keeper", halt.OperationExecute, false)

	println("[SCENARIO] 6. Execution resumes after the halt is lifted")
	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false)
	eq(groupID, dueIDs(dca.GetExecutableGroups("", 10)))
	testing.SetRealm(keeperRealm)

	// The order created during the withdraw halt joins this round.
	executedAmountIn, _ := dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	eq(int64(2000), executedAmountIn)
	testing.SetRealm(aliceRealm)

	safeRefund, _ := dca.CancelOrder(cross(cur), safeID)
	eq(int64(1000), safeRefund)

	withdrawHaltRefund, _ := dca.CancelOrder(cross(cur), withdrawHaltID)
	eq(int64(1000), withdrawHaltRefund)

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
}

// Output:
// [SCENARIO] 1. Execute halt blocks execution and new orders
// [SCENARIO] 2. Claim and cancel still work
// [SCENARIO] 3. Halting another target does not affect DCA
// [SCENARIO] 4. Withdraw halt for every target blocks withdrawals and execution, not new orders
// [SCENARIO] 5. Only admin may halt or add targets; unknown targets and operations are rejected
// [SCENARIO] 6. Execution resumes after the halt is lifted
// [SCENARIO] done
