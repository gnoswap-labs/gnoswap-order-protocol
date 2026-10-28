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

func main(cur realm) {
	setupPoolAndLiquidity(cur)

	println("[SCENARIO] 1. Daily orders pick an hour, weekly and 30-day orders a day; minute and hourly orders have one slot")

	config := mustConfig(dca.GetConfig())
	eq(minute, config.SlotStep(minute))
	eq(hour, config.SlotStep(hour))
	eq(hour, config.SlotStep(day))
	eq(day, config.SlotStep(week))
	eq(day, config.SlotStep(month))

	fund(cur, aliceRealm, aliceAddr, 10_000)
	fund(cur, bobRealm, bobAddr, 10_000)
	fund(cur, carolRealm, carolAddr, 10_000)

	testing.SetRealm(aliceRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, day, 9*hour+30*minute, 1000, 2) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, month, 12*hour, 1000, 2) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, month, month, 1000, 2) })

	println("[SCENARIO] 2. Each slot is its own group")

	morningID := fooPath + ":" + barPath + ":86400:32400" // 09:00 UTC
	eveningID := fooPath + ":" + barPath + ":86400:75600" // 21:00 UTC

	dca.CreateOrder(cross(cur), fooPath, barPath, day, 9*hour, 1000, 2)
	testing.SetRealm(bobRealm)
	dca.CreateOrder(cross(cur), fooPath, barPath, day, 21*hour, 2000, 2)
	testing.SetRealm(carolRealm)
	dca.CreateOrder(cross(cur), fooPath, barPath, day, 9*hour, 500, 2)

	eq(morningID+","+eveningID, strings.Join(mustGroupIDs(dca.GetGroupIDs(0, 10)), ","))
	morning := mustGroup(dca.GetGroup(morningID))
	evening := mustGroup(dca.GetGroup(eveningID))

	eq(9*hour, morning.SlotOffset())
	eq(int64(1500), morning.OrderAmount()) // alice and carol
	eq(int64(2000), evening.OrderAmount()) // bob

	println("[SCENARIO] 3. The first round waits for the slot instead of running at creation")

	now := time.Now().Unix()
	ok(morning.NextExecutionTimestamp() > now, "a new group must wait for its slot")
	ok(morning.NextExecutionTimestamp()-now < day, "the first slot must be within one interval")
	eq(9*hour, morning.NextExecutionTimestamp()%day)
	eq(21*hour, evening.NextExecutionTimestamp()%day)
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))
	println("[INFO] created at", now, "morning slot", morning.NextExecutionTimestamp(), "evening slot", evening.NextExecutionTimestamp())

	println("[SCENARIO] 4. At 09:00 only the morning group is due")
	skipTo(morning.NextExecutionTimestamp())
	eq(morningID, dueIDs(dca.GetExecutableGroups("", 10)))
	testing.SetRealm(keeperRealm)

	in1, _ := dca.ExecuteGroup(cross(cur), morningID, 0, 0)
	eq(int64(1500), in1)
	eq(morning.NextExecutionTimestamp()+day, mustGroup(dca.GetGroup(morningID)).NextExecutionTimestamp())

	println("[SCENARIO] 5. At 21:00 the evening group is due")
	skipTo(evening.NextExecutionTimestamp())
	eq(eveningID, dueIDs(dca.GetExecutableGroups("", 10)))
	in2, _ := dca.ExecuteGroup(cross(cur), eveningID, 0, 0)
	eq(int64(2000), in2)

	println("[SCENARIO] 6. A late keeper does not shift the slot")
	skipTo(morning.NextExecutionTimestamp() + day + 2*hour) // 11:00 the next day

	in3, _ := dca.ExecuteGroup(cross(cur), morningID, 0, 0)
	eq(int64(1500), in3)
	eq(int64(0), mustGroup(dca.GetGroup(morningID)).OrderAmount()) // both orders finished

	println("[SCENARIO] 7. An idle group restarts at its next slot, not at creation")
	testing.SetRealm(aliceRealm)
	dca.CreateOrder(cross(cur), fooPath, barPath, day, 9*hour, 1000, 1)
	restarted := mustGroup(dca.GetGroup(morningID))
	ok(restarted.NextExecutionTimestamp() > time.Now().Unix(), "an idle group must wait for its slot")
	eq(9*hour, restarted.NextExecutionTimestamp()%day)
	eq("", dueIDs(dca.GetExecutableGroups("", 10)))

	println("[SCENARIO] 8. Weekly slots count days from Thursday, the weekday of the unix epoch")

	mondayID := fooPath + ":" + barPath + ":604800:345600"
	dca.CreateOrder(cross(cur), fooPath, barPath, week, 4*day, 1000, 1) // Monday 00:00 UTC
	monday := mustGroup(dca.GetGroup(mondayID)).NextExecutionTimestamp()
	eq(int64(0), monday%day)
	eq(int64(4), (monday/day)%7) // 4 days after a Thursday
	println("[INFO] weekly Monday slot", monday)

	println("[SCENARIO] 8-1. 30-day slots are days of the 30-day cycle from the unix epoch")

	cycleDayID := fooPath + ":" + barPath + ":2592000:1209600"
	dca.CreateOrder(cross(cur), fooPath, barPath, month, 14*day, 1000, 1) // day 14 of the cycle
	cycleDay := mustGroup(dca.GetGroup(cycleDayID)).NextExecutionTimestamp()
	eq(14*day, cycleDay%month)
	ok(cycleDay > time.Now().Unix() && cycleDay-time.Now().Unix() <= month, "the first slot must be within one interval")
	println("[INFO] 30-day cycle day 14 slot", cycleDay)

	println("[SCENARIO] 9. Only admin or governance sets a slot step that divides the interval")
	testing.SetRealm(keeperRealm)
	aborts(cur, "unauthorized", func() { dca.SetSlotStep(cross(cur), day, 30*minute) })
	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-003]", func() { dca.SetSlotStep(cross(cur), 120, minute) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-029]", func() { dca.SetSlotStep(cross(cur), day, 7*hour) })
	aborts(cur, "[GNOSWAP-ORDER-DCA-029]", func() { dca.SetSlotStep(cross(cur), day, 0) })
	eq(hour, mustConfig(dca.GetConfig()).SlotStep(day))

	println("[SCENARIO] 10. A finer step opens half-hour slots to new orders")
	dca.SetSlotStep(cross(cur), day, 30*minute)
	eq(30*minute, mustConfig(dca.GetConfig()).SlotStep(day))
	testing.SetRealm(bobRealm)
	dca.CreateOrder(cross(cur), fooPath, barPath, day, 9*hour+30*minute, 1000, 1)
	eq(9*hour+30*minute, mustGroup(dca.GetGroup(fooPath+":"+barPath+":86400:34200")).SlotOffset())

	println("[SCENARIO] 11. A coarser step rejects new orders at removed slots; existing groups keep running")
	testing.SetRealm(adminRealm)
	dca.SetSlotStep(cross(cur), day, 12*hour)
	testing.SetRealm(bobRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, day, 21*hour, 1000, 1) })

	evening = mustGroup(dca.GetGroup(eveningID))
	eq(int64(2000), evening.OrderAmount()) // bob's last round
	skipTo(evening.NextExecutionTimestamp())
	testing.SetRealm(keeperRealm)

	in4, _ := dca.ExecuteGroup(cross(cur), eveningID, 0, 0)
	eq(int64(2000), in4)

	println("[SCENARIO] done")
}

func fund(cur realm, userRealm runtime.Realm, user address, amount int64) {
	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), user, amount)
	testing.SetRealm(userRealm)
	foo.Approve(cross(cur), dca.Address(), amount)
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

func mustGroup(group *pdca.Group, err error) *pdca.Group {
	if err != nil {
		panic(err.Error())
	}

	return group
}

func mustConfig(config *pdca.Config, err error) *pdca.Config {
	if err != nil {
		panic(err.Error())
	}

	return config
}

func mustGroupIDs(groupIDs []string, err error) []string {
	if err != nil {
		panic(err.Error())
	}

	return groupIDs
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
// [SCENARIO] 1. Daily orders pick an hour, weekly and 30-day orders a day; minute and hourly orders have one slot
// [SCENARIO] 2. Each slot is its own group
// [SCENARIO] 3. The first round waits for the slot instead of running at creation
// [INFO] created at 1234567890 morning slot 1234602000 evening slot 1234645200
// [SCENARIO] 4. At 09:00 only the morning group is due
// [SCENARIO] 5. At 21:00 the evening group is due
// [SCENARIO] 6. A late keeper does not shift the slot
// [SCENARIO] 7. An idle group restarts at its next slot, not at creation
// [SCENARIO] 8. Weekly slots count days from Thursday, the weekday of the unix epoch
// [INFO] weekly Monday slot 1234742400
// [SCENARIO] 8-1. 30-day slots are days of the 30-day cycle from the unix epoch
// [INFO] 30-day cycle day 14 slot 1235001600
// [SCENARIO] 9. Only admin or governance sets a slot step that divides the interval
// [SCENARIO] 10. A finer step opens half-hour slots to new orders
// [SCENARIO] 11. A coarser step rejects new orders at removed slots; existing groups keep running
// [SCENARIO] done
