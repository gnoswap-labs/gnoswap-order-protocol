// PKGPATH: gno.land/r/demo/main

// DCA order - sequential owners in one group. user0's order runs rounds 1-3
// alone and ends unclaimed; the group goes idle, then user1 and user2 join
// it for rounds 4-6. When all three claim afterwards, in a mixed order, each
// owner receives exactly the output of the rounds its order sold in: user0
// only rounds 1-3, user1 and user2 only their pro-rata shares of rounds 4-6.
// The expected amounts are recomputed here from the printed round results
// with the contract's Q128 accumulator rule, independently of the harness
// model.

package main

import (
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

// roundResult is one executed round: the input sold and the output
// credited to its orders.
type roundResult struct {
	amountIn  int64
	amountOut int64
}

var (
	groupID = h.FooBar(h.Minute)
	q128    = u256.Zero().Lsh(u256.One(), 128)

	user0Order *h.Order
	user1Order *h.Order
	user2Order *h.Order

	rounds         []roundResult
	user0Claimable int64
)

func main(cur realm) {
	setup(cur)
	runUser0Alone(cur)
	checkIdleGroup()
	joinUser1AndUser2(cur)
	runRounds4To6(cur)
	claimInMixedOrder(cur)
	checkTotals()

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	println()
}

func runUser0Alone(cur realm) {
	println("[SCENARIO] 1. user0 sells 50000 FOO per round alone for rounds 1-3")

	testing.SetRealm(h.User("user0"))
	user0Order = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 50_000, 3)

	for i := 0; i < 3; i++ {
		executeRound(cur)
	}

	println()
}

func checkIdleGroup() {
	println("[SCENARIO] 2. The group is idle; user0's output waits unclaimed")

	group := h.MustGroup(dca.GetGroup(groupID))
	h.Eq(uint64(3), group.Round())
	h.Eq(int64(0), group.OrderAmount())
	h.Ok(h.OrderExists(user0Order.ID), "user0's order stays until claimed")

	user0Claimable = dca.GetClaimableAmount(user0Order.ID)
	h.Eq(expectedShare(user0Order.Ape, 0, 3), user0Claimable)
	h.Eq(user0Order.Owed(), user0Claimable)

	h.Info("GetGroup " + h.Label(groupID))
	h.Detail("group", ufmt.Sprintf("round %d, orderAmount 0 FOO", group.Round()))
	h.Info(ufmt.Sprintf("GetClaimableAmount order #%d", user0Order.ID))
	h.Detail("result", ufmt.Sprintf("%d BAR for user0, the output of rounds 1-3", user0Claimable))
	println()
}

func joinUser1AndUser2(cur realm) {
	println("[SCENARIO] 3. user1 (1000 FOO) and user2 (3000 FOO) join the idle group for rounds 4-6")

	testing.SetRealm(h.User("user1"))
	user1Order = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1000, 3)

	testing.SetRealm(h.User("user2"))
	user2Order = h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3000, 3)

	// The new orders start after round 3 and owe nothing from rounds 1-3.
	h.Eq(uint64(3), user1Order.Start)
	h.Eq(uint64(3), user2Order.Start)
	h.Eq(int64(0), dca.GetClaimableAmount(user1Order.ID))
	h.Eq(int64(0), dca.GetClaimableAmount(user2Order.ID))
	h.Eq(user0Claimable, dca.GetClaimableAmount(user0Order.ID))

	h.Info("GetClaimableAmount after the join")
	h.Detail("result", ufmt.Sprintf("user0 %d BAR, user1 0 BAR, user2 0 BAR", user0Claimable))
	println()
}

func runRounds4To6(cur realm) {
	println("[SCENARIO] 4. Rounds 4-6 sell 4000 FOO each; user0's claimable stays frozen")

	for i := 0; i < 3; i++ {
		executeRound(cur)
		h.Eq(user0Claimable, dca.GetClaimableAmount(user0Order.ID))
	}

	h.Eq(expectedShare(user1Order.Ape, 3, 6), dca.GetClaimableAmount(user1Order.ID))
	h.Eq(expectedShare(user2Order.Ape, 3, 6), dca.GetClaimableAmount(user2Order.ID))

	h.Info("GetClaimableAmount after round 6")
	h.Detail("result", ufmt.Sprintf("user0 %d BAR, user1 %d BAR, user2 %d BAR",
		dca.GetClaimableAmount(user0Order.ID), dca.GetClaimableAmount(user1Order.ID), dca.GetClaimableAmount(user2Order.ID)))
	println()
}

func claimInMixedOrder(cur realm) {
	println("[SCENARIO] 5. user2, user0, then user1 claim; each receives only its own rounds")

	claim(cur, "user2", user2Order, expectedShare(user2Order.Ape, 3, 6))
	claim(cur, "user0", user0Order, expectedShare(user0Order.Ape, 0, 3))
	claim(cur, "user1", user1Order, expectedShare(user1Order.Ape, 3, 6))

	for _, o := range []*h.Order{user0Order, user1Order, user2Order} {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
	}

	println()
}

func checkTotals() {
	println("[SCENARIO] 6. Payouts plus dust equal the output of all six rounds")

	totalOut := int64(0)
	for _, r := range rounds {
		totalOut += r.amountOut
	}

	paid := user0Order.Paid + user1Order.Paid + user2Order.Paid
	dust := h.Escrow(h.BarPath)

	h.Eq(h.ModelGroup(groupID).TotalOut, totalOut)
	h.Eq(h.TotalPaid(h.BarPath), paid)
	h.Eq(totalOut, paid+dust)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Ok(dust >= 0 && dust <= int64(len(rounds)), "at most one unit of dust per round")

	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR dust stays in escrow", totalOut, paid, dust))
	println()
}

// executeRound runs the group's next round as the keeper and records it.
func executeRound(cur realm) {
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)

	in, out := h.Execute(0, cur, groupID)
	rounds = append(rounds, roundResult{amountIn: in, amountOut: out})

	h.Info(ufmt.Sprintf("Round %d: %d FOO sold, %d BAR credited to orders", len(rounds), in, out))
}

// claim claims an order as its owner and checks the payout and the
// owner's balance against the expected share.
func claim(cur realm, name string, o *h.Order, expected int64) {
	testing.SetRealm(h.User(name))

	h.Eq(expected, dca.GetClaimableAmount(o.ID))

	before := h.BalanceOf(h.BarPath, o.Owner)
	paid := h.Claim(0, cur, o)

	h.Eq(expected, paid)
	h.Eq(before+expected, h.BalanceOf(h.BarPath, o.Owner))
	h.Info(ufmt.Sprintf("%s: expected %d BAR, paid %d BAR (pro-rata floor %d BAR)", name, expected, paid, o.FloorSum))
}

// expectedShare is what an order selling ape per round is owed for rounds
// (from, to]: ape * sum(floor(out * 2^128 / in)) / 2^128, rounded down,
// the contract's accumulator rule over the recorded rounds.
func expectedShare(ape int64, from int, to int) int64 {
	acc := u256.Zero()

	for _, r := range rounds[from:to] {
		delta := u256.MulDiv(u256.NewUint(uint64(r.amountOut)), q128, u256.NewUint(uint64(r.amountIn)))
		acc = u256.Zero().Add(acc, delta)
	}

	return int64(u256.MulDiv(acc, u256.NewUint(uint64(ape)), q128).Uint64())
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 1. user0 sells 50000 FOO per round alone for rounds 1-3
// [INFO] CreateOrder by user0
//     input   : FOO -> BAR, interval 60s, slot offset 0, 50000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 150000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 150000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49802
//     round   : 1, sold 50000 FOO, swap out 49802 BAR, router fee 74 BAR, execution fee 74 BAR
//     orders  : receive 49728 BAR, next round at 1234567980
//     escrow  : 100000 FOO, 49728 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1: 50000 FOO sold, 49728 BAR credited to orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49607
//     round   : 2, sold 50000 FOO, swap out 49607 BAR, router fee 74 BAR, execution fee 74 BAR
//     orders  : receive 49533 BAR, next round at 1234568040
//     escrow  : 50000 FOO, 99261 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2: 50000 FOO sold, 49533 BAR credited to orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49413
//     round   : 3, sold 50000 FOO, swap out 49413 BAR, router fee 74 BAR, execution fee 74 BAR
//     orders  : receive 49339 BAR, next round at 1234568100
//     escrow  : 0 FOO, 148600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3: 50000 FOO sold, 49339 BAR credited to orders
//
// [SCENARIO] 2. The group is idle; user0's output waits unclaimed
// [INFO] GetGroup FOO>BAR:60:0
//     group   : round 3, orderAmount 0 FOO
// [INFO] GetClaimableAmount order #1
//     result  : 148599 BAR for user0, the output of rounds 1-3
//
// [SCENARIO] 3. user1 (1000 FOO) and user2 (3000 FOO) join the idle group for rounds 4-6
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 4-6, deposit 3000 FOO, next round at 1234568040
//     logs    : rounds 4-6
//     escrow  : 3000 FOO, 148600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 3 rounds
//     order   : #3 in FOO>BAR:60:0, rounds 4-6, deposit 9000 FOO, next round at 1234568040
//     logs    : rounds 4-6
//     escrow  : 12000 FOO, 148600 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetClaimableAmount after the join
//     result  : user0 148599 BAR, user1 0 BAR, user2 0 BAR
//
// [SCENARIO] 4. Rounds 4-6 sell 4000 FOO each; user0's claimable stays frozen
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3945
//     round   : 4, sold 4000 FOO, swap out 3945 BAR, router fee 5 BAR, execution fee 5 BAR
//     orders  : receive 3940 BAR, next round at 1234568100
//     escrow  : 8000 FOO, 152540 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4: 4000 FOO sold, 3940 BAR credited to orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3944
//     round   : 5, sold 4000 FOO, swap out 3944 BAR, router fee 5 BAR, execution fee 5 BAR
//     orders  : receive 3939 BAR, next round at 1234568160
//     escrow  : 4000 FOO, 156479 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5: 4000 FOO sold, 3939 BAR credited to orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3943
//     round   : 6, sold 4000 FOO, swap out 3943 BAR, router fee 5 BAR, execution fee 5 BAR
//     orders  : receive 3938 BAR, next round at 1234568220
//     escrow  : 0 FOO, 160417 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6: 4000 FOO sold, 3938 BAR credited to orders
// [INFO] GetClaimableAmount after round 6
//     result  : user0 148599 BAR, user1 2954 BAR, user2 8862 BAR
//
// [SCENARIO] 5. user2, user0, then user1 claim; each receives only its own rounds
// [INFO] Claim order #3 by user2
//     paid    : 8862 BAR to user2, 8862 BAR claimed in total, completed
//     escrow  : 0 FOO, 151555 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] user2: expected 8862 BAR, paid 8862 BAR (pro-rata floor 8862 BAR)
// [INFO] Claim order #1 by user0
//     paid    : 148599 BAR to user0, 148599 BAR claimed in total, completed
//     escrow  : 0 FOO, 2956 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] user0: expected 148599 BAR, paid 148599 BAR (pro-rata floor 148600 BAR)
// [INFO] Claim order #2 by user1
//     paid    : 2954 BAR to user1, 2954 BAR claimed in total, completed
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] user1: expected 2954 BAR, paid 2954 BAR (pro-rata floor 2953 BAR)
//
// [SCENARIO] 6. Payouts plus dust equal the output of all six rounds
// [INFO] Total: orders received 160417 BAR, owners were paid 160415 BAR, 2 BAR dust stays in escrow
//
// [SCENARIO] done
