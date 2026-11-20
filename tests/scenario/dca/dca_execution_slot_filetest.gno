// PKGPATH: gno.land/r/demo/main

// DCA order - execution slots: orders pick the slot of their interval
// (e.g. 09:00 UTC daily), each slot is its own group, and rounds stay on the
// slot even when a keeper is late.

package main

import (
	"chain/runtime"
	"strings"
	"testing"
	"time"

	rotree "gno.land/p/nt/bptree/rotree/v0"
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
	hour       int64  = 60 * minute
	day        int64  = 24 * hour
	week       int64  = 7 * day
	month      int64  = 30 * day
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
	carolAddr    = testutils.TestAddress("carol")
	carolRealm   = testing.NewUserRealm(carolAddr)
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

var (
	morningID = fooPath + ":" + barPath + ":86400:32400" // 09:00 UTC
	eveningID = fooPath + ":" + barPath + ":86400:75600" // 21:00 UTC

	morning *pdca.Group
	evening *pdca.Group
)

func main(cur realm) {
	setup(cur)
	rejectOffSlotOffsets(cur)
	createOneGroupPerSlot(cur)
	waitForTheFirstSlot()
	runTheMorningSlot(cur)
	runTheEveningSlot(cur)
	keepTheSlotWhenTheKeeperIsLate(cur)
	restartIdleGroupAtItsSlot(cur)
	countWeeklySlotsFromThursday(cur)
	countMonthlySlotsFromTheEpoch(cur)
	rejectInvalidSlotSteps(cur)
	openHalfHourSlots(cur)
	closeSlotsWithACoarserStep(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper by admin")

	setupPoolAndLiquidity(cur)
	println()
}

func rejectOffSlotOffsets(cur realm) {
	println("[SCENARIO] 1. Daily orders pick an hour, weekly and 30-day orders a day; minute and hourly orders have one slot")

	config := dca.GetConfig()
	eq(minute, config.SlotStep(minute))
	eq(hour, config.SlotStep(hour))
	eq(hour, config.SlotStep(day))
	eq(day, config.SlotStep(week))
	eq(day, config.SlotStep(month))
	info("GetConfig slot steps")
	detail("minute", ufmt.Sprintf("%ds", config.SlotStep(minute)))
	detail("hour", ufmt.Sprintf("%ds", config.SlotStep(hour)))
	detail("day", ufmt.Sprintf("%ds", config.SlotStep(day)))
	detail("week", ufmt.Sprintf("%ds", config.SlotStep(week)))
	detail("30 days", ufmt.Sprintf("%ds", config.SlotStep(month)))

	fund(cur, aliceRealm, aliceAddr, 10_000)
	fund(cur, bobRealm, bobAddr, 10_000)
	fund(cur, carolRealm, carolAddr, 10_000)

	testing.SetRealm(aliceRealm)
	info("CreateOrder by alice: daily at 09:30 UTC (not a whole hour)")
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, day, 9*hour+30*minute, 1000, 2) })
	info("CreateOrder by alice: every 30 days at 12:00 UTC (not a whole day)")
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, month, 12*hour, 1000, 2) })
	info("CreateOrder by alice: every 30 days at slot offset 30 days (outside the interval)")
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, month, month, 1000, 2) })
	println()
}

func createOneGroupPerSlot(cur realm) {
	println("[SCENARIO] 2. Each slot is its own group")

	createOrder(cur, "alice", day, 9*hour, 1000, 2)
	testing.SetRealm(bobRealm)
	createOrder(cur, "bob", day, 21*hour, 2000, 2)
	testing.SetRealm(carolRealm)
	createOrder(cur, "carol", day, 9*hour, 500, 2)

	groupIDs := treeKeys(dca.GetGroups())
	eq(morningID+","+eveningID, groupIDs)
	morning = mustGroup(dca.GetGroup(morningID))
	evening = mustGroup(dca.GetGroup(eveningID))

	eq(9*hour, morning.SlotOffset())
	eq(int64(1500), morning.OrderAmount()) // alice and carol
	eq(int64(2000), evening.OrderAmount()) // bob

	info("GetGroups")
	detail("morning", ufmt.Sprintf("FOO>BAR:86400:32400 (09:00 UTC), orderAmount %d FOO", morning.OrderAmount()))
	detail("evening", ufmt.Sprintf("FOO>BAR:86400:75600 (21:00 UTC), orderAmount %d FOO", evening.OrderAmount()))
	println()
}

func waitForTheFirstSlot() {
	println("[SCENARIO] 3. The first round waits for the slot instead of running at creation")

	now := time.Now().Unix()
	ok(morning.NextExecutionTimestamp() > now, "a new group must wait for its slot")
	ok(morning.NextExecutionTimestamp()-now < day, "the first slot must be within one interval")
	eq(9*hour, morning.NextExecutionTimestamp()%day)
	eq(21*hour, evening.NextExecutionTimestamp()%day)
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	info(ufmt.Sprintf("Created at %d: no group is due yet", now))
	detail("morning", ufmt.Sprintf("first round at %d", morning.NextExecutionTimestamp()))
	detail("evening", ufmt.Sprintf("first round at %d", evening.NextExecutionTimestamp()))
	println()
}

func runTheMorningSlot(cur realm) {
	println("[SCENARIO] 4. At 09:00 only the morning group is due")
	skipTo(morning.NextExecutionTimestamp())
	eq(morningID, dueIDs(dca.GetExecutableGroups("", 10)))
	info("GetExecutableGroups at 09:00: FOO>BAR:86400:32400")
	testing.SetRealm(keeperRealm)

	in1, out1 := dca.ExecuteGroup(cross(cur), morningID, 0, 0, 0)
	eq(int64(1500), in1)
	eq(morning.NextExecutionTimestamp()+day, mustGroup(dca.GetGroup(morningID)).NextExecutionTimestamp())
	printRound("FOO>BAR:86400:32400", morningID, in1, out1)
	println()
}

func runTheEveningSlot(cur realm) {
	println("[SCENARIO] 5. At 21:00 the evening group is due")
	skipTo(evening.NextExecutionTimestamp())
	eq(eveningID, dueIDs(dca.GetExecutableGroups("", 10)))
	info("GetExecutableGroups at 21:00: FOO>BAR:86400:75600")

	in2, out2 := dca.ExecuteGroup(cross(cur), eveningID, 0, 0, 0)
	eq(int64(2000), in2)
	printRound("FOO>BAR:86400:75600", eveningID, in2, out2)
	println()
}

func keepTheSlotWhenTheKeeperIsLate(cur realm) {
	println("[SCENARIO] 6. A late keeper does not shift the slot")
	skipTo(morning.NextExecutionTimestamp() + day + 2*hour) // 11:00 the next day
	info(ufmt.Sprintf("Time is 11:00 UTC the next day (%d)", time.Now().Unix()))

	in3, out3 := dca.ExecuteGroup(cross(cur), morningID, 0, 0, 0)
	eq(int64(1500), in3)
	eq(int64(0), mustGroup(dca.GetGroup(morningID)).OrderAmount()) // both orders finished
	printRound("FOO>BAR:86400:32400", morningID, in3, out3)
	println()
}

func restartIdleGroupAtItsSlot(cur realm) {
	println("[SCENARIO] 7. An idle group restarts at its next slot, not at creation")
	testing.SetRealm(aliceRealm)
	createOrder(cur, "alice", day, 9*hour, 1000, 1)

	restarted := mustGroup(dca.GetGroup(morningID))
	ok(restarted.NextExecutionTimestamp() > time.Now().Unix(), "an idle group must wait for its slot")
	eq(9*hour, restarted.NextExecutionTimestamp()%day)
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	info("GetExecutableGroups: none")
	println()
}

func countWeeklySlotsFromThursday(cur realm) {
	println("[SCENARIO] 8. Weekly slots count days from Thursday, the weekday of the unix epoch")

	mondayID := fooPath + ":" + barPath + ":604800:345600"

	createOrder(cur, "alice", week, 4*day, 1000, 1) // Monday 00:00 UTC

	monday := mustGroup(dca.GetGroup(mondayID)).NextExecutionTimestamp()
	eq(int64(0), monday%day)
	eq(int64(4), (monday/day)%7) // 4 days after a Thursday
	info(ufmt.Sprintf("Weekly Monday slot runs at %d (day %d since the epoch)", monday, monday/day))
	println()
}

func countMonthlySlotsFromTheEpoch(cur realm) {
	println("[SCENARIO] 8-1. 30-day slots are days of the 30-day cycle from the unix epoch")

	cycleDayID := fooPath + ":" + barPath + ":2592000:1209600"

	createOrder(cur, "alice", month, 14*day, 1000, 1) // day 14 of the cycle

	cycleDay := mustGroup(dca.GetGroup(cycleDayID)).NextExecutionTimestamp()
	eq(14*day, cycleDay%month)
	ok(cycleDay > time.Now().Unix() && cycleDay-time.Now().Unix() <= month, "the first slot must be within one interval")
	info(ufmt.Sprintf("30-day cycle day 14 slot runs at %d", cycleDay))
	println()
}

func rejectInvalidSlotSteps(cur realm) {
	println("[SCENARIO] 9. Only admin or governance sets a slot step that divides the interval")
	testing.SetRealm(keeperRealm)
	info("SetSlotStep by keeper (not admin): interval 86400s, step 1800s")
	aborts(cur, "unauthorized", func() { dca.SetSlotStep(cross(cur), day, 30*minute) })
	testing.SetRealm(adminRealm)
	info("SetSlotStep by admin: interval 120s (not allowed), step 60s")
	aborts(cur, "[GNOSWAP-ORDER-DCA-003]", func() { dca.SetSlotStep(cross(cur), 120, minute) })
	info("SetSlotStep by admin: interval 86400s, step 25200s (not a divisor)")
	aborts(cur, "[GNOSWAP-ORDER-DCA-020]", func() { dca.SetSlotStep(cross(cur), day, 7*hour) })
	info("SetSlotStep by admin: interval 86400s, step 0")
	aborts(cur, "[GNOSWAP-ORDER-DCA-020]", func() { dca.SetSlotStep(cross(cur), day, 0) })
	eq(hour, dca.GetConfig().SlotStep(day))
	info(ufmt.Sprintf("Daily slot step stays %ds", dca.GetConfig().SlotStep(day)))
	println()
}

func openHalfHourSlots(cur realm) {
	println("[SCENARIO] 10. A finer step opens half-hour slots to new orders")
	dca.SetSlotStep(cross(cur), day, 30*minute)
	eq(30*minute, dca.GetConfig().SlotStep(day))
	info("SetSlotStep by admin")
	detail("input", "interval 86400s, step 1800s")
	detail("result", ufmt.Sprintf("daily slot step is %ds", dca.GetConfig().SlotStep(day)))

	testing.SetRealm(bobRealm)
	createOrder(cur, "bob", day, 9*hour+30*minute, 1000, 1)
	eq(9*hour+30*minute, mustGroup(dca.GetGroup(fooPath+":"+barPath+":86400:34200")).SlotOffset())
	println()
}

func closeSlotsWithACoarserStep(cur realm) {
	println("[SCENARIO] 11. A coarser step rejects new orders at removed slots; existing groups keep running")
	testing.SetRealm(adminRealm)
	dca.SetSlotStep(cross(cur), day, 12*hour)
	info("SetSlotStep by admin")
	detail("input", "interval 86400s, step 43200s")
	detail("result", ufmt.Sprintf("daily slot step is %ds", dca.GetConfig().SlotStep(day)))

	testing.SetRealm(bobRealm)
	info("CreateOrder by bob: daily at 21:00 UTC (a removed slot)")
	aborts(cur, "[GNOSWAP-ORDER-DCA-019]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, day, 21*hour, 1000, 1) })

	evening = mustGroup(dca.GetGroup(eveningID))
	eq(int64(2000), evening.OrderAmount()) // bob's last round
	skipTo(evening.NextExecutionTimestamp())
	testing.SetRealm(keeperRealm)

	in4, out4 := dca.ExecuteGroup(cross(cur), eveningID, 0, 0, 0)
	eq(int64(2000), in4)
	printRound("FOO>BAR:86400:75600", eveningID, in4, out4)
	println()
}

// createOrder creates an order selling FOO for BAR as the current realm and
// prints it.
func createOrder(cur realm, owner string, interval int64, slotOffset int64, amountPerExecution int64, executionCount int64) uint64 {
	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, interval, slotOffset, amountPerExecution, executionCount)
	groupID := ufmt.Sprintf("%s:%s:%d:%d", fooPath, barPath, interval, slotOffset)
	group := mustGroup(dca.GetGroup(groupID))

	info("CreateOrder by " + owner)
	detail("input", ufmt.Sprintf("FOO -> BAR, interval %ds, slot offset %ds, %d FOO per round, %d rounds", interval, slotOffset, amountPerExecution, executionCount))
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:%d:%d, group orderAmount %d FOO, next round at %d", orderID, interval, slotOffset, group.OrderAmount(), group.NextExecutionTimestamp()))

	return orderID
}

// printRound prints an executed round as an action block.
func printRound(label string, groupID string, in int64, out int64) {
	group := mustGroup(dca.GetGroup(groupID))

	info("ExecuteGroup " + label + " by keeper")
	detail("round", ufmt.Sprintf("%d, sold %d FOO, orders receive %d BAR", group.Round(), in, out))
	detail("next", ufmt.Sprintf("orderAmount %d FOO, next round at %d", group.OrderAmount(), group.NextExecutionTimestamp()))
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

func fund(cur realm, userRealm runtime.Realm, user address, amount int64) {
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), user, amount)
	testing.SetRealm(userRealm)
	foo.Approve(cross(cur), dca.Address(), amount)
	info(ufmt.Sprintf("Fund %s with %d FOO approved to the DCA realm", nameOf(user), amount))
}

// nameOf returns the test account name of a user address.
func nameOf(user address) string {
	switch user {
	case aliceAddr:
		return "alice"
	case bobAddr:
		return "bob"
	case carolAddr:
		return "carol"
	}

	return user.String()
}

// skipTo skips blocks (5s each) until timestamp is reached.
func skipTo(timestamp int64) {
	wait := timestamp - time.Now().Unix()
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

func mustGroup(group *pdca.Group, err error) *pdca.Group {
	if err != nil {
		panic(err.Error())
	}

	return group
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	info("CreatePool BAR/FOO fee 500 at tick 0 by admin")
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, pool.GetPoolPath(barPath, fooPath, fee500))
	dca.SetPairPriceLimit(cross(cur), fooPath, barPath, "1")
	dca.SetPairPriceLimit(cross(cur), barPath, fooPath, "1")
	// The loose limit sits far from every pool price: turn the deviation check off.
	dca.SetMaxPoolPriceDeviationRate(cross(cur), 0)
	// The rounds run days apart with no manager refreshing the limits.
	dca.SetMaxPairPriceLimitAge(cross(cur), 7*24*60*60)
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

// treeKeys joins the keys of a read-only tree in key order.
func treeKeys(tree *rotree.ReadOnlyTree) string {
	keys := []string{}
	tree.Iterate("", "", func(key string, _ any) bool {
		keys = append(keys, key)
		return false
	})

	return strings.Join(keys, ",")
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper by admin
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin
// [INFO] Transfer 50000000 FOO and 50000000 BAR from admin to lp
// [INFO] Mint BAR/FOO fee 500 position by lp
//     input   : ticks -10000 to 10000, 10000000 BAR and 10000000 FOO desired
//
// [SCENARIO] 1. Daily orders pick an hour, weekly and 30-day orders a day; minute and hourly orders have one slot
// [INFO] GetConfig slot steps
//     minute  : 60s
//     hour    : 3600s
//     day     : 3600s
//     week    : 86400s
//     30 days : 86400s
// [INFO] Fund alice with 10000 FOO approved to the DCA realm
// [INFO] Fund bob with 10000 FOO approved to the DCA realm
// [INFO] Fund carol with 10000 FOO approved to the DCA realm
// [INFO] CreateOrder by alice: daily at 09:30 UTC (not a whole hour)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [INFO] CreateOrder by alice: every 30 days at 12:00 UTC (not a whole day)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [INFO] CreateOrder by alice: every 30 days at slot offset 30 days (outside the interval)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
//
// [SCENARIO] 2. Each slot is its own group
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 86400s, slot offset 32400s, 1000 FOO per round, 2 rounds
//     order   : #1 in FOO>BAR:86400:32400, group orderAmount 1000 FOO, next round at 1234602000
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 86400s, slot offset 75600s, 2000 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:86400:75600, group orderAmount 2000 FOO, next round at 1234645200
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 86400s, slot offset 32400s, 500 FOO per round, 2 rounds
//     order   : #3 in FOO>BAR:86400:32400, group orderAmount 1500 FOO, next round at 1234602000
// [INFO] GetGroups
//     morning : FOO>BAR:86400:32400 (09:00 UTC), orderAmount 1500 FOO
//     evening : FOO>BAR:86400:75600 (21:00 UTC), orderAmount 2000 FOO
//
// [SCENARIO] 3. The first round waits for the slot instead of running at creation
// [INFO] Created at 1234567890: no group is due yet
//     morning : first round at 1234602000
//     evening : first round at 1234645200
//
// [SCENARIO] 4. At 09:00 only the morning group is due
// [INFO] GetExecutableGroups at 09:00: FOO>BAR:86400:32400
// [INFO] ExecuteGroup FOO>BAR:86400:32400 by keeper
//     round   : 1, sold 1500 FOO, orders receive 1498 BAR
//     next    : orderAmount 1500 FOO, next round at 1234688400
//
// [SCENARIO] 5. At 21:00 the evening group is due
// [INFO] GetExecutableGroups at 21:00: FOO>BAR:86400:75600
// [INFO] ExecuteGroup FOO>BAR:86400:75600 by keeper
//     round   : 1, sold 2000 FOO, orders receive 1998 BAR
//     next    : orderAmount 2000 FOO, next round at 1234731600
//
// [SCENARIO] 6. A late keeper does not shift the slot
// [INFO] Time is 11:00 UTC the next day (1234695600)
// [INFO] ExecuteGroup FOO>BAR:86400:32400 by keeper
//     round   : 2, sold 1500 FOO, orders receive 1498 BAR
//     next    : orderAmount 0 FOO, next round at 1234774800
//
// [SCENARIO] 7. An idle group restarts at its next slot, not at creation
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 86400s, slot offset 32400s, 1000 FOO per round, 1 rounds
//     order   : #4 in FOO>BAR:86400:32400, group orderAmount 1000 FOO, next round at 1234774800
// [INFO] GetExecutableGroups: none
//
// [SCENARIO] 8. Weekly slots count days from Thursday, the weekday of the unix epoch
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 604800s, slot offset 345600s, 1000 FOO per round, 1 rounds
//     order   : #5 in FOO>BAR:604800:345600, group orderAmount 1000 FOO, next round at 1234742400
// [INFO] Weekly Monday slot runs at 1234742400 (day 14291 since the epoch)
//
// [SCENARIO] 8-1. 30-day slots are days of the 30-day cycle from the unix epoch
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 2592000s, slot offset 1209600s, 1000 FOO per round, 1 rounds
//     order   : #6 in FOO>BAR:2592000:1209600, group orderAmount 1000 FOO, next round at 1235001600
// [INFO] 30-day cycle day 14 slot runs at 1235001600
//
// [SCENARIO] 9. Only admin or governance sets a slot step that divides the interval
// [INFO] SetSlotStep by keeper (not admin): interval 86400s, step 1800s
// [EXPECT] reverted with "unauthorized"
// [INFO] SetSlotStep by admin: interval 120s (not allowed), step 60s
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-003]"
// [INFO] SetSlotStep by admin: interval 86400s, step 25200s (not a divisor)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-020]"
// [INFO] SetSlotStep by admin: interval 86400s, step 0
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-020]"
// [INFO] Daily slot step stays 3600s
//
// [SCENARIO] 10. A finer step opens half-hour slots to new orders
// [INFO] SetSlotStep by admin
//     input   : interval 86400s, step 1800s
//     result  : daily slot step is 1800s
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 86400s, slot offset 34200s, 1000 FOO per round, 1 rounds
//     order   : #7 in FOO>BAR:86400:34200, group orderAmount 1000 FOO, next round at 1234776600
//
// [SCENARIO] 11. A coarser step rejects new orders at removed slots; existing groups keep running
// [INFO] SetSlotStep by admin
//     input   : interval 86400s, step 43200s
//     result  : daily slot step is 43200s
// [INFO] CreateOrder by bob: daily at 21:00 UTC (a removed slot)
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-019]"
// [INFO] ExecuteGroup FOO>BAR:86400:75600 by keeper
//     round   : 2, sold 2000 FOO, orders receive 1998 BAR
//     next    : orderAmount 0 FOO, next round at 1234818000
//
// [SCENARIO] done
