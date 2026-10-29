// PKGPATH: gno.land/r/demo/main

// DCA order - keeper claims: ClaimGroupOrders pays owners without Claim,
// in pages bounded by maxOrderCount and maxClaimBatchSize, and releases the
// execution logs whose rounds all executed. Orders added or cancelled between
// pages are neither skipped nor paid twice, and finished orders leave the
// group index.

package main

import (
	"chain/runtime"
	"strings"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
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

// paid tracks what each owner should have received through ClaimGroupOrders.
var paid = map[address]int64{}

func main(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)

	setupPoolAndLiquidity(cur)

	id1 := createOrder(cur, aliceRealm, 1000)
	id2 := createOrder(cur, bobRealm, 2000)
	id3 := createOrder(cur, carolRealm, 500)
	id4 := createOrder(cur, aliceRealm, 1500)
	id5 := createOrder(cur, bobRealm, 700)
	owners := map[uint64]address{id1: aliceAddr, id2: bobAddr, id3: carolAddr, id4: aliceAddr, id5: bobAddr}

	skipToSlot(groupID)
	testing.SetRealm(keeperRealm)

	_, out1 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	println("[SCENARIO] 1. Page 1 pays the first two orders; their logs wait for round 2")
	// A 2-round order holds a single log of rounds 1-2.
	eq(int64(1), logCount(id1))
	eq(int64(1), logCount(id2))
	expectOwed(id1, owners)
	expectOwed(id2, owners)

	claimedOrderCount, cursor := claimPage(cur, 0, 2)
	eq(2, claimedOrderCount)
	eq(id2, cursor)
	eq(int64(0), dca.GetClaimableAmount(id1))
	eq(int64(0), dca.GetClaimableAmount(id2))
	eq(int64(1), logCount(id1)) // round 2 has not run
	eq(int64(1), logCount(id2))
	eq(int64(1), logCount(id4)) // not on the page yet

	println("[SCENARIO] 2. Between pages: carol cancels, dave joins")
	testing.SetRealm(carolRealm)

	_, carolOut := dca.CancelOrder(cross(cur), id3)
	paid[carolAddr] += carolOut
	id6 := createOrder(cur, daveRealm, 1000)
	owners[id6] = daveAddr

	eq("1,2,4,5,6", joinIDs(dca.GetOrderIDsByGroup(groupID, 0, 10)))

	println("[SCENARIO] 3. Page 2 continues after the cursor without skipping or repeating")
	expectOwed(id4, owners)
	expectOwed(id5, owners)

	claimedOrderCount, cursor = claimPage(cur, cursor, 2)
	eq(2, claimedOrderCount)
	eq(id5, cursor)
	eq(int64(1), logCount(id4))
	eq(int64(1), logCount(id5))

	println("[SCENARIO] 4. Dave joined after round 1, so the last page pays and releases nothing")

	claimedOrderCount, cursor = claimPage(cur, cursor, 2)
	eq(0, claimedOrderCount)
	eq(uint64(0), cursor)
	assertBalances()
	eq(int64(1), logCount(id6)) // rounds 2 and 3, neither executed

	println("[SCENARIO] 5. Claimed orders have nothing left to claim or release")
	testing.SetRealm(aliceRealm)
	eq(int64(0), dca.Claim(cross(cur), id1))

	println("[SCENARIO] 6. maxClaimBatchSize caps a page; finished orders are completed and leave the index")
	testing.SetRealm(adminRealm)
	dca.SetMaxClaimBatchSize(cross(cur), 2)
	testing.SkipHeights(minute / 5)
	testing.SetRealm(keeperRealm)

	_, out2 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	for _, id := range []uint64{id1, id2, id4, id5, id6} {
		expectOwed(id, owners)
	}

	cursor = 0
	pages := 0

	for {
		claimedOrderCount, cursor = claimPage(cur, cursor, 100)
		pages++

		if cursor == 0 {
			break
		}

		eq(2, claimedOrderCount) // capped at maxClaimBatchSize, not 100
	}

	eq(3, pages)
	assertBalances()

	// Completed and cancelled orders are deleted.
	for _, id := range []uint64{id1, id2, id3, id4, id5} {
		ok(!orderExists(id), "finished orders are deleted")
	}

	ok(orderExists(id6), "dave's order is still running")
	eq(int64(1), logCount(id6)) // its log of rounds 2-3 waits for round 3
	eq("6", joinIDs(dca.GetOrderIDsByGroup(groupID, 0, 10)))

	println("[SCENARIO] 7. Paid output never exceeds what the rounds received")

	totalPaid := int64(0)
	for _, amount := range paid {
		totalPaid += amount
	}

	ok(totalPaid <= out1+out2, "paid more than received")
	eq(out1+out2-totalPaid, bar.BalanceOf(dca.Address()))
	println("[INFO] rounds out:", out1, out2, "paid:", totalPaid, "left in escrow:", bar.BalanceOf(dca.Address()))

	println("[SCENARIO] done")
}

func claimPage(cur realm, cursor uint64, maxOrderCount int) (int, uint64) {
	testing.SetRealm(keeperRealm)
	return dca.ClaimGroupOrders(cross(cur), groupID, cursor, maxOrderCount)
}

// expectOwed records an order's claimable output as owed to its owner.
func expectOwed(orderID uint64, owners map[uint64]address) {
	paid[owners[orderID]] += dca.GetClaimableAmount(orderID)
}

func assertBalances() {
	for owner, amount := range paid {
		eq(amount, bar.BalanceOf(owner))
	}
}

func createOrder(cur realm, user runtime.Realm, amountPerExecution int64) uint64 {
	total := amountPerExecution * 2

	testing.SetRealm(adminRealm)
	foo.Transfer(cross(cur), user.Address(), total)
	testing.SetRealm(user)
	foo.Approve(cross(cur), dca.Address(), total)

	return dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, amountPerExecution, 2)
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

// Output:
// [SCENARIO] 1. Page 1 pays the first two orders; their logs wait for round 2
// [SCENARIO] 2. Between pages: carol cancels, dave joins
// [SCENARIO] 3. Page 2 continues after the cursor without skipping or repeating
// [SCENARIO] 4. Dave joined after round 1, so the last page pays and releases nothing
// [SCENARIO] 5. Claimed orders have nothing left to claim or release
// [SCENARIO] 6. maxClaimBatchSize caps a page; finished orders are completed and leave the index
// [SCENARIO] 7. Paid output never exceeds what the rounds received
// [INFO] rounds out: 5679 6173 paid: 11847 left in escrow: 5
// [SCENARIO] done
