// PKGPATH: gno.land/r/demo/main

// DCA order - keeper claims: ClaimGroupOrders pays owners without Claim,
// in pages bounded by maxOrderCount and maxClaimBatchSize, and releases the
// execution logs of executed rounds. Orders added or cancelled between pages
// are neither skipped nor paid twice, and finished orders leave the group
// index.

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
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
	minute     int64  = 60

	// Blocks advance 5 seconds; 61 blocks cover the default 300s TWAP window.
	twapWarmupHeights int64 = 61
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
	groupID      = fooPath + ":" + barPath + ":60"
)

// paid tracks what each owner should have received through ClaimGroupOrders.
var paid = map[address]int64{}

func main(cur realm) {
	setupPoolAndLiquidity(cur)

	id1 := createOrder(cur, aliceRealm, 1000)
	id2 := createOrder(cur, bobRealm, 2000)
	id3 := createOrder(cur, carolRealm, 500)
	id4 := createOrder(cur, aliceRealm, 1500)
	id5 := createOrder(cur, bobRealm, 700)
	owners := map[uint64]address{id1: aliceAddr, id2: bobAddr, id3: carolAddr, id4: aliceAddr, id5: bobAddr}

	testing.SetRealm(keeperRealm)
	_, out1 := dca.ExecuteGroup(cross(cur), groupID, 0, 0)

	println("[SCENARIO] 1. Page 1 claims the first two orders and releases the executed log")
	eq(2, len(executionLogs(groupID)))
	expectOwed(id1, owners)
	expectOwed(id2, owners)
	claimedOrderCount, cursor := claimPage(cur, 0, 2)
	eq(2, claimedOrderCount)
	eq(id2, cursor)
	eq(int64(0), dca.GetClaimableAmount(id1))
	eq(int64(0), dca.GetClaimableAmount(id2))
	eq(1, len(executionLogs(groupID)))
	eq(uint64(2), executionLogs(groupID)[0].Round())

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

	println("[SCENARIO] 4. Dave joined after round 1, so the last page pays and releases nothing")
	claimedOrderCount, cursor = claimPage(cur, cursor, 2)
	eq(0, claimedOrderCount)
	eq(uint64(0), cursor)
	assertBalances()
	eq(2, len(executionLogs(groupID))) // dave allocated round 3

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
	order6 := mustOrder(dca.GetOrder(id6))
	eq(pdca.OrderStatusActive, order6.Status())
	eq(1, len(executionLogs(groupID))) // round 2 log released, round 3 left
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

	return dca.CreateOrder(cross(cur), fooPath, barPath, minute, amountPerExecution, 2)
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
func joinIDs(orderIDs []uint64, err error) string {
	if err != nil {
		panic(err.Error())
	}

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

// executionLogs returns a group's unreleased execution logs.
func executionLogs(groupID string) []*pdca.ExecutionLog {
	logs, err := dca.GetExecutionLogs(groupID, 100)
	if err != nil {
		panic(err.Error())
	}

	return logs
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

	// Grow the oracle buffer and let a full TWAP window pass,
	// so the default price guard can evaluate rounds.
	pool.IncreaseObservationCardinalityNext(cross(cur), barPath, fooPath, fee500, 32)
	testing.SkipHeights(twapWarmupHeights)
}

// Output:
// [SCENARIO] 1. Page 1 claims the first two orders and releases the executed log
// [SCENARIO] 2. Between pages: carol cancels, dave joins
// [SCENARIO] 3. Page 2 continues after the cursor without skipping or repeating
// [SCENARIO] 4. Dave joined after round 1, so the last page pays and releases nothing
// [SCENARIO] 5. Claimed orders have nothing left to claim or release
// [SCENARIO] 6. maxClaimBatchSize caps a page; finished orders are completed and leave the index
// [SCENARIO] 7. Paid output never exceeds what the rounds received
// [INFO] rounds out: 5687 6182 paid: 11864 left in escrow: 5
// [SCENARIO] done
