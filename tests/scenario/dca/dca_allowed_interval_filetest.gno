// PKGPATH: gno.land/r/demo/main

// DCA order - allowed intervals are admin-managed: removing an interval
// blocks new orders but keeps existing orders and groups running, and an
// added interval opens a new group.

package main

import (
	"chain/runtime"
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
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	dca "gno.land/r/gnoswap/order/dca"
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

func main(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)

	setupPoolAndLiquidity(cur)

	println("[SCENARIO] 1. Alice orders 3 rounds every minute; round 1 runs")

	aliceID := createOrder(cur, aliceRealm, minute, 1000, 3)

	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)
	dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	println("[SCENARIO] 2. Admin removes the 1-minute interval")
	testing.SetRealm(adminRealm)
	dca.RemoveAllowedInterval(cross(cur), minute)
	ok(!dca.GetConfig().IsAllowedInterval(minute), "1-minute interval removed")

	println("[SCENARIO] 3. New 1-minute orders are rejected")
	fundAndApprove(cur, bobRealm, 1000)
	testing.SetRealm(bobRealm)
	aborts(cur, "[GNOSWAP-ORDER-DCA-003]", func() {
		dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1)
	})

	println("[SCENARIO] 4. The existing order keeps running to completion")
	testing.SetRealm(keeperRealm)

	for i := 0; i < 2; i++ {
		testing.SkipHeights(minute / 5)
		dca.ExecuteGroup(cross(cur), groupID, 0, 0)
	}

	testing.SetRealm(aliceRealm)
	ok(dca.Claim(cross(cur), aliceID) > 0, "alice is paid for all rounds")
	ok(!orderExists(aliceID), "completed orders are deleted")

	println("[SCENARIO] 5. An added interval opens a new group")
	testing.SetRealm(adminRealm)
	dca.AddAllowedInterval(cross(cur), 120)
	testing.SetRealm(bobRealm)
	// A new interval starts with a single slot, offset 0.
	eq(int64(120), dca.GetConfig().SlotStep(120))
	aborts(cur, "[GNOSWAP-ORDER-DCA-028]", func() { dca.CreateOrder(cross(cur), fooPath, barPath, 120, 60, 1000, 1) })
	dca.CreateOrder(cross(cur), fooPath, barPath, 120, 0, 1000, 1)
	_, err := dca.GetGroup(fooPath + ":" + barPath + ":120:0")
	ok(err == nil, "120s group exists")

	println("[SCENARIO] 6. Re-adding the 1-minute interval allows it again")
	testing.SetRealm(adminRealm)
	dca.AddAllowedInterval(cross(cur), minute)
	fundAndApprove(cur, bobRealm, 1000)
	testing.SetRealm(bobRealm)
	dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 1000, 1)

	println("[SCENARIO] done")
}

func createOrder(cur realm, user runtime.Realm, interval int64, amountPerExecution int64, executionCount int64) uint64 {
	fundAndApprove(cur, user, amountPerExecution*executionCount)
	testing.SetRealm(user)

	return dca.CreateOrder(cross(cur), fooPath, barPath, interval, 0, amountPerExecution, executionCount)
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
	dca.AddWhitelistedPool(cross(cur), pool.GetPoolPath(barPath, fooPath, fee500))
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
	if !uassert.AbortsContains(t, cur, substr, fn) {
		panic("expected abort containing " + substr)
	}
}

// Output:
// [SCENARIO] 1. Alice orders 3 rounds every minute; round 1 runs
// [SCENARIO] 2. Admin removes the 1-minute interval
// [SCENARIO] 3. New 1-minute orders are rejected
// [SCENARIO] 4. The existing order keeps running to completion
// [SCENARIO] 5. An added interval opens a new group
// [SCENARIO] 6. Re-adding the 1-minute interval allows it again
// [SCENARIO] done
