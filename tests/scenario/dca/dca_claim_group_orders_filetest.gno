// PKGPATH: gno.land/r/demo/main

// DCA order - keeper claims: ClaimGroupOrders pays owners without Claim,
// in pages bounded by maxOrderCount and maxClaimBatchSize, and releases the
// execution logs whose rounds all executed. Orders added or cancelled between
// pages are neither skipped nor paid twice, and finished orders leave the
// group index. Every payout is net of the order's 15 bps execution fee,
// which stays pending until the next round forwards it to protocol_fee.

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
	bps        int64  = 10_000
	feeRate    int64  = 15 // the default execution fee rate, snapshotted by every order
)

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	poolAddr, _  = access.GetAddress(prbac.ROLE_POOL.String())
	pfAddr, _    = access.GetAddress(prbac.ROLE_PROTOCOL_FEE.String())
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

// paid tracks what each owner should have received through ClaimGroupOrders,
// net of the execution fee.
var paid = map[address]int64{}

var (
	id1, id2, id3, id4, id5, id6 uint64
	owners                       map[uint64]address
	cursor                       uint64
	out1, out2                   int64
	forwardedFee                 int64 // pending fee round 2 sent to protocol_fee
)

func main(cur realm) {
	setup(cur)
	payFirstPage(cur)
	changeOrdersBetweenPages(cur)
	continueAfterCursor(cur)
	payNothingToLateJoiner(cur)
	leaveNothingToClaim(cur)
	capPagesByMaxClaimBatchSize(cur)
	checkPaidWithinReceived()

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper by admin")

	setupPoolAndLiquidity(cur)

	id1 = createOrder(cur, aliceRealm, 1000)
	id2 = createOrder(cur, bobRealm, 2000)
	id3 = createOrder(cur, carolRealm, 500)
	id4 = createOrder(cur, aliceRealm, 1500)
	id5 = createOrder(cur, bobRealm, 700)
	owners = map[uint64]address{id1: aliceAddr, id2: bobAddr, id3: carolAddr, id4: aliceAddr, id5: bobAddr}

	skipToSlot(groupID)

	out1 = executeGroup(cur)

	println()
}

func payFirstPage(cur realm) {
	println("[SCENARIO] 1. Page 1 pays the first two orders; their logs wait for round 2")

	// A 2-round order holds a single log of rounds 1-2.
	eq(int64(1), logCount(id1))
	eq(int64(1), logCount(id2))
	expectOwed(id1, owners)
	expectOwed(id2, owners)

	claimedOrderCount := 0
	claimedOrderCount, cursor = claimPage(cur, 0, 2)
	eq(2, claimedOrderCount)
	eq(id2, cursor)
	eq(int64(0), dca.GetClaimableAmount(id1))
	eq(int64(0), dca.GetClaimableAmount(id2))
	eq(int64(1), logCount(id1)) // round 2 has not run
	eq(int64(1), logCount(id2))
	eq(int64(1), logCount(id4)) // not on the page yet
	checkFee(id1)
	checkFee(id2)
	info("Orders #1 and #2 have 0 BAR left to claim and keep their log of rounds 1-2; order #4 is not paid yet")

	println()
}

func changeOrdersBetweenPages(cur realm) {
	println("[SCENARIO] 2. Between pages: carol cancels, dave joins")

	testing.SetRealm(carolRealm)

	carolRefund, carolOut := dca.CancelOrder(cross(cur), id3)
	paid[carolAddr] += carolOut

	info(ufmt.Sprintf("CancelOrder order #%d by carol", id3))
	detail("result", ufmt.Sprintf("refund %d FOO, paid %d BAR", carolRefund, carolOut))

	id6 = createOrder(cur, daveRealm, 1000)
	owners[id6] = daveAddr

	ids := joinIDs(dca.GetOrderIDsByGroup(groupID, 0, 10))
	eq("1,2,4,5,6", ids)
	info("GetOrderIDsByGroup " + label(groupID) + ": " + ids)

	println()
}

func continueAfterCursor(cur realm) {
	println("[SCENARIO] 3. Page 2 continues after the cursor without skipping or repeating")

	expectOwed(id4, owners)
	expectOwed(id5, owners)

	claimedOrderCount := 0
	claimedOrderCount, cursor = claimPage(cur, cursor, 2)
	eq(2, claimedOrderCount)
	eq(id5, cursor)
	eq(int64(1), logCount(id4))
	eq(int64(1), logCount(id5))
	checkFee(id4)
	checkFee(id5)

	println()
}

func payNothingToLateJoiner(cur realm) {
	println("[SCENARIO] 4. Dave joined after round 1, so the last page pays and releases nothing")

	claimedOrderCount := 0
	claimedOrderCount, cursor = claimPage(cur, cursor, 2)
	eq(0, claimedOrderCount)
	eq(uint64(0), cursor)
	assertBalances()
	eq(int64(1), logCount(id6)) // rounds 2 and 3, neither executed
	info(ufmt.Sprintf("Order #%d keeps its log of rounds 2-3", id6))

	println()
}

func leaveNothingToClaim(cur realm) {
	println("[SCENARIO] 5. Claimed orders have nothing left to claim or release")

	testing.SetRealm(aliceRealm)

	claimed := dca.Claim(cross(cur), id1)
	eq(int64(0), claimed)
	info(ufmt.Sprintf("Claim order #%d by alice", id1))
	detail("paid", ufmt.Sprintf("%d BAR", claimed))

	println()
}

func capPagesByMaxClaimBatchSize(cur realm) {
	println("[SCENARIO] 6. maxClaimBatchSize caps a page; finished orders are completed and leave the index")

	testing.SetRealm(adminRealm)
	dca.SetMaxClaimBatchSize(cross(cur), 2)
	info("SetMaxClaimBatchSize 2 by admin")
	testing.SkipHeights(minute / 5)

	// Round 2 forwards the fees the round 1 payouts left pending.
	forwardedFee = dca.GetPendingExecutionFeeAmount(barPath)
	ok(forwardedFee > 0, "the round 1 payouts must leave execution fees pending")

	pfBefore := bar.BalanceOf(pfAddr)
	out2 = executeGroup(cur)

	eq(pfBefore+forwardedFee, bar.BalanceOf(pfAddr))
	eq(int64(0), dca.GetPendingExecutionFeeAmount(barPath))

	for _, id := range []uint64{id1, id2, id4, id5, id6} {
		expectOwed(id, owners)
	}

	cursor = 0
	pages := 0
	claimedOrderCount := 0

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

	ids := joinIDs(dca.GetOrderIDsByGroup(groupID, 0, 10))
	eq("6", ids)
	info(ufmt.Sprintf("%d pages; orders #1-#5 are deleted, GetOrderIDsByGroup %s: %s", pages, label(groupID), ids))

	println()
}

func checkPaidWithinReceived() {
	println("[SCENARIO] 7. Paid output and execution fees never exceed what the rounds received")

	totalPaid := int64(0)
	for _, amount := range paid {
		totalPaid += amount
	}

	// Fees charged: forwarded by round 2, plus those of the round 2 payouts.
	pending := dca.GetPendingExecutionFeeAmount(barPath)
	charged := forwardedFee + pending
	ok(totalPaid+charged <= out1+out2, "paid more than received")
	eq(out1+out2-totalPaid-forwardedFee, bar.BalanceOf(dca.Address()))

	// Each order's fee rounds down on its own gross output: the sum is at
	// most one unit per order below the fee of the summed gross output.
	gross := totalPaid + charged
	ok(charged <= feeOf(gross) && feeOf(gross)-charged <= 6, "execution fees must be 15 bps of the gross payouts")

	info(ufmt.Sprintf("Rounds 1 and 2 credited %d + %d BAR, owners were paid %d BAR net, execution fees %d BAR (%d forwarded, %d pending), %d BAR stays in escrow",
		out1, out2, totalPaid, charged, forwardedFee, pending, bar.BalanceOf(dca.Address())))

	println()
}

// executeGroup runs the group's round as the keeper, without a floor,
// and returns the output credited to orders.
func executeGroup(cur realm) int64 {
	testing.SetRealm(keeperRealm)

	in, out := dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	info("ExecuteGroup " + label(groupID) + " by keeper")
	detail("input", "expectedAmountIn 0, amountOutMin 0")
	detail("result", ufmt.Sprintf("sold %d FOO, orders receive %d BAR", in, out))

	return out
}

func claimPage(cur realm, cursor uint64, maxOrderCount int) (int, uint64) {
	testing.SetRealm(keeperRealm)

	claimedOrderCount, nextCursor := dca.ClaimGroupOrders(cross(cur), groupID, cursor, maxOrderCount)
	info("ClaimGroupOrders " + label(groupID) + " by keeper")
	detail("input", ufmt.Sprintf("startAfterID %d, maxCount %d", cursor, maxOrderCount))
	detail("result", ufmt.Sprintf("claimed %d orders, next cursor %d", claimedOrderCount, nextCursor))

	return claimedOrderCount, nextCursor
}

// checkFee checks that a paid order's lifetime execution fee is exactly the
// fee of its lifetime gross output at its snapshotted rate.
func checkFee(orderID uint64) {
	order := mustOrder(dca.GetOrder(orderID))
	fee := int64(order.ExecutionFeeAmount().Uint64())
	eq(feeRate, order.ExecutionFeeRate())
	ok(fee > 0, "a paid order must be charged an execution fee")
	eq(feeOf(int64(order.ClaimedAmount().Uint64())+fee), fee)
}

// feeOf is the execution fee of a gross output at the default rate.
func feeOf(gross int64) int64 { return gross * feeRate / bps }

// expectOwed records an order's claimable output, net of its execution fee,
// as owed to its owner.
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

	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, amountPerExecution, 2)

	info("CreateOrder by " + name(user.Address()))
	detail("input", ufmt.Sprintf("FOO -> BAR, interval 60s, slot offset 0, %d FOO per round, 2 rounds", amountPerExecution))
	detail("order", ufmt.Sprintf("#%d in %s, deposit %d FOO", orderID, label(groupID), total))

	return orderID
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

// name returns the test account name of an address.
func name(addr address) string {
	switch addr {
	case aliceAddr:
		return "alice"
	case bobAddr:
		return "bob"
	case carolAddr:
		return "carol"
	case daveAddr:
		return "dave"
	}

	return addr.String()
}

// label shortens a group ID: FOO>BAR:<interval>:<slotOffset>.
func label(groupID string) string {
	parts := strings.Split(groupID, ":")
	if len(parts) != 4 {
		return groupID
	}

	return parts[0][strings.LastIndex(parts[0], ".")+1:] + ">" + parts[1][strings.LastIndex(parts[1], ".")+1:] + ":" + parts[2] + ":" + parts[3]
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
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #1 in FOO>BAR:60:0, deposit 2000 FOO
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, deposit 4000 FOO
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, interval 60s, slot offset 0, 500 FOO per round, 2 rounds
//     order   : #3 in FOO>BAR:60:0, deposit 1000 FOO
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1500 FOO per round, 2 rounds
//     order   : #4 in FOO>BAR:60:0, deposit 3000 FOO
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 700 FOO per round, 2 rounds
//     order   : #5 in FOO>BAR:60:0, deposit 1400 FOO
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     result  : sold 5700 FOO, orders receive 5695 BAR
//
// [SCENARIO] 1. Page 1 pays the first two orders; their logs wait for round 2
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 2
//     result  : claimed 2 orders, next cursor 2
// [INFO] Orders #1 and #2 have 0 BAR left to claim and keep their log of rounds 1-2; order #4 is not paid yet
//
// [SCENARIO] 2. Between pages: carol cancels, dave joins
// [INFO] CancelOrder order #3 by carol
//     result  : refund 500 FOO, paid 499 BAR
// [INFO] CreateOrder by dave
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 2 rounds
//     order   : #6 in FOO>BAR:60:0, deposit 2000 FOO
// [INFO] GetOrderIDsByGroup FOO>BAR:60:0: 1,2,4,5,6
//
// [SCENARIO] 3. Page 2 continues after the cursor without skipping or repeating
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 2, maxCount 2
//     result  : claimed 2 orders, next cursor 5
//
// [SCENARIO] 4. Dave joined after round 1, so the last page pays and releases nothing
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 5, maxCount 2
//     result  : claimed 0 orders, next cursor 0
// [INFO] Order #6 keeps its log of rounds 2-3
//
// [SCENARIO] 5. Claimed orders have nothing left to claim or release
// [INFO] Claim order #1 by alice
//     paid    : 0 BAR
//
// [SCENARIO] 6. maxClaimBatchSize caps a page; finished orders are completed and leave the index
// [INFO] SetMaxClaimBatchSize 2 by admin
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 0, amountOutMin 0
//     result  : sold 6200 FOO, orders receive 6191 BAR
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 0, maxCount 100
//     result  : claimed 2 orders, next cursor 2
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 2, maxCount 100
//     result  : claimed 2 orders, next cursor 5
// [INFO] ClaimGroupOrders FOO>BAR:60:0 by keeper
//     input   : startAfterID 5, maxCount 100
//     result  : claimed 1 orders, next cursor 0
// [INFO] 3 pages; orders #1-#5 are deleted, GetOrderIDsByGroup FOO>BAR:60:0: 6
//
// [SCENARIO] 7. Paid output and execution fees never exceed what the rounds received
// [INFO] Rounds 1 and 2 credited 5695 + 6191 BAR, owners were paid 11869 BAR net, execution fees 14 BAR (6 forwarded, 8 pending), 11 BAR stays in escrow
//
// [SCENARIO] done
