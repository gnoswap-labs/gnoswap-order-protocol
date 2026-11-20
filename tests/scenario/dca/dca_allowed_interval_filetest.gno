// PKGPATH: gno.land/r/demo/main

// DCA order - allowed intervals are admin-managed: removing an interval
// blocks new orders but keeps existing orders and groups running, and an
// added interval opens a new group.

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
	carolAddr    = testutils.TestAddress("carol")
	carolRealm   = testing.NewUserRealm(carolAddr)
	daveAddr     = testutils.TestAddress("dave")
	daveRealm    = testing.NewUserRealm(daveAddr)
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
	groupID      = fooPath + ":" + barPath + ":60:0"
)

var aliceID uint64

func main(cur realm) {
	setup(cur)
	runFirstRound(cur)
	removeMinuteInterval(cur)
	rejectNewMinuteOrders(cur)
	finishExistingOrder(cur)
	addTwoMinuteInterval(cur)
	readdMinuteInterval(cur)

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

func runFirstRound(cur realm) {
	println("[SCENARIO] 1. Alice orders 3 rounds every minute; round 1 runs")

	aliceID = createOrder(cur, aliceRealm, minute, 1000, 3)

	skipToSlot(groupID)
	executeGroup(cur, groupID)
	println()
}

func removeMinuteInterval(cur realm) {
	println("[SCENARIO] 2. Admin removes the 1-minute interval")
	testing.SetRealm(adminRealm)
	dca.RemoveAllowedInterval(cross(cur), minute)
	ok(!dca.GetConfig().IsAllowedInterval(minute), "1-minute interval removed")
	printAllowedIntervals("RemoveAllowedInterval 60s by admin")
	println()
}

func rejectNewMinuteOrders(cur realm) {
	println("[SCENARIO] 3. New 1-minute orders are rejected")
	fundAndApprove(cur, bobRealm, 1000)
	testing.SetRealm(bobRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-003]", func() {
		dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1)
	})
	println()
}

func finishExistingOrder(cur realm) {
	println("[SCENARIO] 4. The existing order keeps running to completion")

	for i := 0; i < 2; i++ {
		testing.SkipHeights(minute / 5)
		executeGroup(cur, groupID)
	}

	testing.SetRealm(aliceRealm)

	paid := dca.Claim(cross(cur), aliceID)
	ok(paid > 0, "alice is paid for all rounds")
	ok(!orderExists(aliceID), "completed orders are deleted")
	info(ufmt.Sprintf("Claim order #%d by alice", aliceID))
	detail("paid", ufmt.Sprintf("%d BAR to alice, order completed and deleted", paid))
	println()
}

func addTwoMinuteInterval(cur realm) {
	println("[SCENARIO] 5. An added interval opens a new group")
	testing.SetRealm(adminRealm)
	dca.AddAllowedInterval(cross(cur), 120)
	printAllowedIntervals("AddAllowedInterval 120s by admin")
	testing.SetRealm(bobRealm)
	// A new interval starts with a single slot, offset 0.
	eq(int64(120), dca.GetConfig().SlotStep(120))
	info(ufmt.Sprintf("Slot step of 120s is %ds: offset 0 only", dca.GetConfig().SlotStep(120)))
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 120, 60, 1000, 1) })

	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, 120, 0, 1000, 1)
	printCreateOrder("bob", orderID, 120, 1000, 1)

	_, err := dca.GetGroup(fooPath + ":" + barPath + ":120:0")
	ok(err == nil, "120s group exists")
	println()
}

func readdMinuteInterval(cur realm) {
	println("[SCENARIO] 6. Re-adding the 1-minute interval allows it again")
	testing.SetRealm(adminRealm)
	dca.AddAllowedInterval(cross(cur), minute)
	printAllowedIntervals("AddAllowedInterval 60s by admin")
	fundAndApprove(cur, bobRealm, 1000)
	testing.SetRealm(bobRealm)

	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1)
	printCreateOrder("bob", orderID, minute, 1000, 1)
	println()
}

// executeGroup runs the group's next round as the keeper and prints it.
func executeGroup(cur realm, groupID string) {
	testing.SetRealm(keeperRealm)

	in, out := dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	group, _ := dca.GetGroup(groupID)

	info("ExecuteGroup FOO>BAR:60:0 by keeper")
	detail("input", "expectedAmountIn 0, amountOutMin 0")
	detail("round", ufmt.Sprintf("%d, sold %d FOO, orders receive %d BAR, next round at %d", group.Round(), in, out, group.NextExecutionTimestamp()))
}

func printCreateOrder(owner string, orderID uint64, interval int64, amountPerExecution int64, executionCount int64) {
	order, _ := dca.GetOrder(orderID)

	info("CreateOrder by " + owner)
	detail("input", ufmt.Sprintf("FOO -> BAR, interval %ds, slot offset 0, %d FOO per round, %d rounds", interval, amountPerExecution, executionCount))
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:%d:0, rounds %d-%d, deposit %d FOO",
		orderID, interval, order.StartRound()+1, order.EndRound(), amountPerExecution*executionCount))
}

func printAllowedIntervals(action string) {
	info(action)

	intervals := []string{}
	for _, interval := range dca.GetConfig().AllowedIntervals() {
		intervals = append(intervals, ufmt.Sprintf("%ds", interval))
	}

	detail("allowed", "intervals "+strings.Join(intervals, ", "))
}

func createOrder(cur realm, user runtime.Realm, interval int64, amountPerExecution int64, executionCount int64) uint64 {
	fundAndApprove(cur, user, amountPerExecution*executionCount)
	testing.SetRealm(user)

	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, interval, 0, amountPerExecution, executionCount)
	printCreateOrder("alice", orderID, interval, amountPerExecution, executionCount)

	return orderID
}

// orderExists reports whether an order is still stored.
func orderExists(orderID uint64) bool {
	_, err := dca.GetOrder(orderID)
	return err == nil
}

func fundAndApprove(cur realm, user runtime.Realm, amount int64) {
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), user.Address(), amount)
	testing.SetRealm(user)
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

var t = &testing.T{}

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

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin
//     mint    : lp adds 10000000 FOO and 10000000 BAR in ticks [-10000, 10000]
//
// [SCENARIO] 1. Alice orders 3 rounds every minute; round 1 runs
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 1, sold 1000 FOO, orders receive 998 BAR, next round at 1234567980
//
// [SCENARIO] 2. Admin removes the 1-minute interval
// [INFO] RemoveAllowedInterval 60s by admin
//     allowed : intervals 3600s, 86400s, 604800s, 2592000s
//
// [SCENARIO] 3. New 1-minute orders are rejected
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
//
// [SCENARIO] 4. The existing order keeps running to completion
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 2, sold 1000 FOO, orders receive 998 BAR, next round at 1234568040
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     round   : 3, sold 1000 FOO, orders receive 998 BAR, next round at 1234568100
// [INFO] Claim order #1 by alice
//     paid    : 2989 BAR to alice, order completed and deleted
//
// [SCENARIO] 5. An added interval opens a new group
// [INFO] AddAllowedInterval 120s by admin
//     allowed : intervals 120s, 3600s, 86400s, 604800s, 2592000s
// [INFO] Slot step of 120s is 120s: offset 0 only
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 120s, slot offset 0, 1000 FOO per round, 1 rounds
//     order   : #2 in FOO>BAR:120:0, rounds 1-1, deposit 1000 FOO
//
// [SCENARIO] 6. Re-adding the 1-minute interval allows it again
// [INFO] AddAllowedInterval 60s by admin
//     allowed : intervals 60s, 120s, 3600s, 86400s, 604800s, 2592000s
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 1 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 4-4, deposit 1000 FOO
//
// [SCENARIO] done
