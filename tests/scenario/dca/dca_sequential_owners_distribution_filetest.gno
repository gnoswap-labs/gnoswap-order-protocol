// PKGPATH: gno.land/r/demo/main

// DCA order - sequential owners in one group. user0's order runs rounds 1-3
// alone and ends unclaimed; the group goes idle, then user1 and user2 join
// it for rounds 4-6. When all three claim afterwards, in a mixed order, each
// owner receives exactly the output of the rounds its order sold in: user0
// only rounds 1-3, user1 and user2 only their pro-rata shares of rounds 4-6,
// less the execution fee of its order's 15 bps rate charged at the payout.
// The expected amounts are recomputed here from the printed round results
// with the contract's Q128 accumulator rule and the fee floor rule,
// independently of the harness model. The payouts leave their fees pending
// until anyone forwards them to protocol_fee.

package main

import (
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

// roundResult is one executed round: the input sold and the whole swap
// output credited to its orders, before their execution fees.
type roundResult struct {
	amountIn  int64
	amountOut int64
}

var (
	groupID = h.FooBar(h.Minute)
	q128    = u256.Zero().Lsh(u256.One(), 128)

	// executionFeeRate is the default rate every order snapshots, in bps.
	executionFeeRate int64 = 15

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
	checkTotals(cur)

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
	h.Eq(expectedNetShare(user0Order.Ape, 0, 3), user0Claimable)
	h.Eq(user0Order.Owed(), user0Claimable)

	h.Info("GetGroup " + h.Label(groupID))
	h.Detail("group", ufmt.Sprintf("round %d, orderAmount 0 FOO", group.Round()))
	h.Info(ufmt.Sprintf("GetClaimableAmount order #%d", user0Order.ID))
	h.Detail("result", ufmt.Sprintf("%d BAR for user0, the output of rounds 1-3 net of its execution fee", user0Claimable))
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

	h.Eq(expectedNetShare(user1Order.Ape, 3, 6), dca.GetClaimableAmount(user1Order.ID))
	h.Eq(expectedNetShare(user2Order.Ape, 3, 6), dca.GetClaimableAmount(user2Order.ID))

	h.Info("GetClaimableAmount after round 6")
	h.Detail("result", ufmt.Sprintf("user0 %d BAR, user1 %d BAR, user2 %d BAR",
		dca.GetClaimableAmount(user0Order.ID), dca.GetClaimableAmount(user1Order.ID), dca.GetClaimableAmount(user2Order.ID)))
	println()
}

func claimInMixedOrder(cur realm) {
	println("[SCENARIO] 5. user2, user0, then user1 claim; each receives only its own rounds, net of its execution fee")

	claim(cur, "user2", user2Order, expectedNetShare(user2Order.Ape, 3, 6))
	claim(cur, "user0", user0Order, expectedNetShare(user0Order.Ape, 0, 3))
	claim(cur, "user1", user1Order, expectedNetShare(user1Order.Ape, 3, 6))

	for _, o := range []*h.Order{user0Order, user1Order, user2Order} {
		h.Ok(!h.OrderExists(o.ID), "completed and deleted")
		h.Eq(executionFeeRate, o.Rate)
	}

	println()
}

func checkTotals(cur realm) {
	println("[SCENARIO] 6. Payouts, execution fees, and dust equal the output of all six rounds")

	totalOut := int64(0)
	for _, r := range rounds {
		totalOut += r.amountOut
	}

	paid := user0Order.Paid + user1Order.Paid + user2Order.Paid
	fees := user0Order.Fee + user1Order.Fee + user2Order.Fee

	// Each order paid once: its fee is the fee of its whole gross share.
	h.Eq(feeOf(expectedGrossShare(user0Order.Ape, 0, 3)), user0Order.Fee)
	h.Eq(feeOf(expectedGrossShare(user1Order.Ape, 3, 6)), user1Order.Fee)
	h.Eq(feeOf(expectedGrossShare(user2Order.Ape, 3, 6)), user2Order.Fee)
	h.Ok(fees > 0, "the payouts charge an execution fee")

	// The payouts left their fees pending; anyone forwards them.
	h.Eq(fees, h.PendingExecutionFee(h.BarPath))
	forwarded, _ := h.CollectPending(0, cur, h.BarPath)
	h.Eq(fees, forwarded)

	dust := h.Escrow(h.BarPath)

	h.Eq(h.ModelGroup(groupID).TotalOut, totalOut)
	h.Eq(h.TotalPaid(h.BarPath), paid)
	h.Eq(h.TotalForwarded(h.BarPath), fees)
	h.Eq(totalOut, paid+fees+dust)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	h.Ok(dust >= 0 && dust <= int64(len(rounds)), "at most one unit of dust per round")

	h.Info(ufmt.Sprintf("Total: orders received %d BAR, owners were paid %d BAR, %d BAR execution fee forwarded, %d BAR dust stays in escrow",
		totalOut, paid, fees, dust))
	println()
}

// executeRound runs the group's next round as the keeper and records it.
func executeRound(cur realm) {
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)

	in, out := h.Execute(0, cur, groupID)
	rounds = append(rounds, roundResult{amountIn: in, amountOut: out})

	h.Info(ufmt.Sprintf("Round %d: %d FOO sold, %d BAR credited to orders before their execution fees", len(rounds), in, out))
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
	h.Info(ufmt.Sprintf("%s: expected %d BAR, paid %d BAR, execution fee %d BAR (gross %d BAR, pro-rata floor %d BAR)",
		name, expected, paid, o.Fee, paid+o.Fee, o.FloorSum))
}

// expectedNetShare is what a single payout of an order selling ape per
// round pays its owner for rounds (from, to]: the gross share less its
// execution fee.
func expectedNetShare(ape int64, from int, to int) int64 {
	gross := expectedGrossShare(ape, from, to)
	return gross - feeOf(gross)
}

// feeOf is floor(gross * rate / 10000), the execution fee of an order's
// first payout.
func feeOf(gross int64) int64 { return gross * executionFeeRate / 10000 }

// expectedGrossShare is the output an order selling ape per round accrued
// for rounds (from, to]: ape * sum(floor(out * 2^128 / in)) / 2^128,
// rounded down, the contract's accumulator rule over the recorded rounds.
func expectedGrossShare(ape int64, from int, to int) int64 {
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
//     input   : FOO -> BAR, interval 60s, slot offset 0, 50000 FOO per round, 3 rounds, execution fee 15 bps
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 150000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 150000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49876
//     round   : 1, sold 50000 FOO, swap out 49876 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 49876 BAR before their execution fees, next round at 1234567980
//     escrow  : 100000 FOO, 49876 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 1: 50000 FOO sold, 49876 BAR credited to orders before their execution fees
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49681
//     round   : 2, sold 50000 FOO, swap out 49681 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 49681 BAR before their execution fees, next round at 1234568040
//     escrow  : 50000 FOO, 99557 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 2: 50000 FOO sold, 49681 BAR credited to orders before their execution fees
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 50000, amountOutMin 49487
//     round   : 3, sold 50000 FOO, swap out 49487 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 49487 BAR before their execution fees, next round at 1234568100
//     escrow  : 0 FOO, 149044 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 3: 50000 FOO sold, 49487 BAR credited to orders before their execution fees
//
// [SCENARIO] 2. The group is idle; user0's output waits unclaimed
// [INFO] GetGroup FOO>BAR:60:0
//     group   : round 3, orderAmount 0 FOO
// [INFO] GetClaimableAmount order #1
//     result  : 148820 BAR for user0, the output of rounds 1-3 net of its execution fee
//
// [SCENARIO] 3. user1 (1000 FOO) and user2 (3000 FOO) join the idle group for rounds 4-6
// [INFO] CreateOrder by user1
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds, execution fee 15 bps
//     order   : #2 in FOO>BAR:60:0, rounds 4-6, deposit 3000 FOO, next round at 1234568040
//     logs    : rounds 4-6
//     escrow  : 3000 FOO, 149044 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] CreateOrder by user2
//     input   : FOO -> BAR, interval 60s, slot offset 0, 3000 FOO per round, 3 rounds, execution fee 15 bps
//     order   : #3 in FOO>BAR:60:0, rounds 4-6, deposit 9000 FOO, next round at 1234568040
//     logs    : rounds 4-6
//     escrow  : 12000 FOO, 149044 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] GetClaimableAmount after the join
//     result  : user0 148820 BAR, user1 0 BAR, user2 0 BAR
//
// [SCENARIO] 4. Rounds 4-6 sell 4000 FOO each; user0's claimable stays frozen
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3950
//     round   : 4, sold 4000 FOO, swap out 3950 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3950 BAR before their execution fees, next round at 1234568100
//     escrow  : 8000 FOO, 152994 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 4: 4000 FOO sold, 3950 BAR credited to orders before their execution fees
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3949
//     round   : 5, sold 4000 FOO, swap out 3949 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3949 BAR before their execution fees, next round at 1234568160
//     escrow  : 4000 FOO, 156943 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 5: 4000 FOO sold, 3949 BAR credited to orders before their execution fees
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 4000, amountOutMin 3948
//     round   : 6, sold 4000 FOO, swap out 3948 BAR, max order fee rate 15 bps, pending execution fee forwarded 0 BAR
//     orders  : receive 3948 BAR before their execution fees, next round at 1234568220
//     escrow  : 0 FOO, 160891 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Round 6: 4000 FOO sold, 3948 BAR credited to orders before their execution fees
// [INFO] GetClaimableAmount after round 6
//     result  : user0 148820 BAR, user1 2957 BAR, user2 8872 BAR
//
// [SCENARIO] 5. user2, user0, then user1 claim; each receives only its own rounds, net of its execution fee
// [INFO] Claim order #3 by user2
//     paid    : 8872 BAR to user2, 8872 BAR claimed in total, execution fee 13 BAR at 15 bps, completed
//     escrow  : 0 FOO, 152019 BAR, pending execution fee 0 FOO / 13 BAR
// [INFO] user2: expected 8872 BAR, paid 8872 BAR, execution fee 13 BAR (gross 8885 BAR, pro-rata floor 8884 BAR)
// [INFO] Claim order #1 by user0
//     paid    : 148820 BAR to user0, 148820 BAR claimed in total, execution fee 223 BAR at 15 bps, completed
//     escrow  : 0 FOO, 3199 BAR, pending execution fee 0 FOO / 236 BAR
// [INFO] user0: expected 148820 BAR, paid 148820 BAR, execution fee 223 BAR (gross 149043 BAR, pro-rata floor 149044 BAR)
// [INFO] Claim order #2 by user1
//     paid    : 2957 BAR to user1, 2957 BAR claimed in total, execution fee 4 BAR at 15 bps, completed
//     escrow  : 0 FOO, 242 BAR, pending execution fee 0 FOO / 240 BAR
// [INFO] user1: expected 2957 BAR, paid 2957 BAR, execution fee 4 BAR (gross 2961 BAR, pro-rata floor 2961 BAR)
//
// [SCENARIO] 6. Payouts, execution fees, and dust equal the output of all six rounds
// [INFO] CollectPendingExecutionFee BAR by user1
//     fee     : forwarded 240 BAR, pending 0 BAR
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Total: orders received 160891 BAR, owners were paid 160649 BAR, 240 BAR execution fee forwarded, 2 BAR dust stays in escrow
//
// [SCENARIO] done
