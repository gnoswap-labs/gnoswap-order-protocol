// PKGPATH: gno.land/r/demo/main

// DCA order - an idle group restarts while an ended order is still
// unclaimed. Order A runs all its rounds and is not claimed; order B is
// created in the idle group and runs its own rounds. B gets nothing from
// A's rounds, A's claimable output, debt, and execution log survive the
// restart unchanged, and each order's logs are released and deleted on its
// own claim. Two fixtures settle in both orders: FOO>BAR claims A then B,
// BAR>FOO claims B then A.

package main

import (
	"strings"
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

// fixture is one group and its two orders.
type fixture struct {
	name        string
	groupID     string
	inputToken  string
	outputToken string
	claimAFirst bool

	orderA *h.Order
	orderB *h.Order

	// A's state once its rounds ended, before B joined.
	claimableA int64
	debtA      string

	// Output credited per round, in order.
	roundOut []int64
	roundIn  []int64
}

var (
	q128 = u256.Zero().Lsh(u256.One(), 128)

	fooBar = &fixture{name: "FOO>BAR", groupID: h.FooBar(h.Minute), inputToken: h.FooPath, outputToken: h.BarPath, claimAFirst: true}
	barFoo = &fixture{name: "BAR>FOO", groupID: h.BarFoo(h.Minute), inputToken: h.BarPath, outputToken: h.FooPath, claimAFirst: false}
)

func main(cur realm) {
	setup(cur)

	runOrderAAlone(cur, fooBar, 1)
	restartWithOrderB(cur, fooBar, 2)
	runOrderBRounds(cur, fooBar, 3)
	settle(cur, fooBar, 4)

	runOrderAAlone(cur, barFoo, 5)
	restartWithOrderB(cur, barFoo, 6)
	runOrderBRounds(cur, barFoo, 7)
	settle(cur, barFoo, 8)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	println()
}

func runOrderAAlone(cur realm, f *fixture, step int) {
	println(ufmt.Sprintf("[SCENARIO] %d. %s: order A (alice, 2000 per round) runs rounds 1-3 and stays unclaimed", step, f.name))

	testing.SetRealm(h.User("alice"))
	f.orderA = h.Create(0, cur, f.inputToken, f.outputToken, h.Minute, 0, 2000, 3)

	for i := 0; i < 3; i++ {
		executeRound(cur, f)
	}

	group := h.MustGroup(dca.GetGroup(f.groupID))
	h.Eq(int64(0), group.OrderAmount())

	f.claimableA = dca.GetClaimableAmount(f.orderA.ID)
	f.debtA = h.MustOrder(dca.GetOrder(f.orderA.ID)).DebtX128().ToString()
	h.Eq(share(f, f.orderA.Ape, 0, 3), f.claimableA)
	h.Eq(1, len(h.ExecutionLogs(f.orderA.ID)))

	h.Info(ufmt.Sprintf("Order #%d (A) after its last round", f.orderA.ID))
	h.Detail("state", ufmt.Sprintf("claimable %s, log rounds 1-3 kept until claimed, group idle", h.Amount(f.claimableA, f.outputToken)))
	println()
}

func restartWithOrderB(cur realm, f *fixture, step int) {
	println(ufmt.Sprintf("[SCENARIO] %d. %s: order B (bob, 1500 per round) restarts the idle group for rounds 4-5", step, f.name))

	testing.SetRealm(h.User("bob"))
	f.orderB = h.Create(0, cur, f.inputToken, f.outputToken, h.Minute, 0, 1500, 2)

	h.Eq(uint64(3), f.orderB.Start)
	h.Eq(int64(0), dca.GetClaimableAmount(f.orderB.ID))
	checkASurvives(f)

	h.Info(ufmt.Sprintf("Order #%d (B) joined the idle group", f.orderB.ID))
	h.Detail("state", ufmt.Sprintf("B claimable 0, A claimable %s and debt unchanged", h.Amount(f.claimableA, f.outputToken)))
	println()
}

func runOrderBRounds(cur realm, f *fixture, step int) {
	println(ufmt.Sprintf("[SCENARIO] %d. %s: rounds 4-5 pay only B; A stays frozen", step, f.name))

	for i := 0; i < 2; i++ {
		executeRound(cur, f)
		checkASurvives(f)
	}

	claimableB := dca.GetClaimableAmount(f.orderB.ID)
	h.Eq(share(f, f.orderB.Ape, 3, 5), claimableB)
	h.Eq(1, len(h.ExecutionLogs(f.orderB.ID)))

	h.Info("GetClaimableAmount after round 5")
	h.Detail("result", ufmt.Sprintf("A %s (rounds 1-3), B %s (rounds 4-5)",
		h.Amount(f.claimableA, f.outputToken), h.Amount(claimableB, f.outputToken)))
	println()
}

func settle(cur realm, f *fixture, step int) {
	if f.claimAFirst {
		println(ufmt.Sprintf("[SCENARIO] %d. %s: A claims first, then B; each claim deletes only its own order and log", step, f.name))
		claimA(cur, f, true)
		claimB(cur, f, false)
	} else {
		println(ufmt.Sprintf("[SCENARIO] %d. %s: B claims first, then A; each claim deletes only its own order and log", step, f.name))
		claimB(cur, f, true)
		claimA(cur, f, false)
	}

	group := h.MustGroup(dca.GetGroup(f.groupID))
	h.Eq(int64(0), group.OrderAmount())
	h.Eq(uint64(5), group.Round())
	println()
}

func claimA(cur realm, f *fixture, otherOpen bool) {
	testing.SetRealm(h.User("alice"))

	paid := h.Claim(0, cur, f.orderA)
	h.Eq(f.claimableA, paid)
	h.Ok(!h.OrderExists(f.orderA.ID), "A completed and deleted")
	checkLogsDeleted(f.orderA.ID)

	if otherOpen {
		// B keeps its claimable output and its log.
		h.Eq(share(f, f.orderB.Ape, 3, 5), dca.GetClaimableAmount(f.orderB.ID))
		h.Eq(1, len(h.ExecutionLogs(f.orderB.ID)))
	}

	h.Info(ufmt.Sprintf("A: expected %s, paid %s", h.Amount(f.claimableA, f.outputToken), h.Amount(paid, f.outputToken)))
}

func claimB(cur realm, f *fixture, otherOpen bool) {
	testing.SetRealm(h.User("bob"))

	want := share(f, f.orderB.Ape, 3, 5)
	paid := h.Claim(0, cur, f.orderB)
	h.Eq(want, paid)
	h.Ok(!h.OrderExists(f.orderB.ID), "B completed and deleted")
	checkLogsDeleted(f.orderB.ID)

	if otherOpen {
		// A keeps its frozen output, debt, and log.
		checkASurvives(f)
	}

	h.Info(ufmt.Sprintf("B: expected %s, paid %s", h.Amount(want, f.outputToken), h.Amount(paid, f.outputToken)))
}

// checkLogsDeleted checks that a finished order's logs went with it:
// they cannot be read once the order is deleted.
func checkLogsDeleted(orderID uint64) {
	_, err := dca.GetOrderExecutionLogs(orderID, 10)
	h.Ok(err != nil && strings.Contains(err.Error(), "[GNOSWAP-ORDER-DCA-006]"), "logs deleted with the order")
}

// checkASurvives checks that order A still holds the claimable output,
// debt, and execution log it had when its rounds ended.
func checkASurvives(f *fixture) {
	h.Eq(f.claimableA, dca.GetClaimableAmount(f.orderA.ID))
	h.Eq(f.debtA, h.MustOrder(dca.GetOrder(f.orderA.ID)).DebtX128().ToString())
	h.Eq(1, len(h.ExecutionLogs(f.orderA.ID)))
}

func executeRound(cur realm, f *fixture) {
	h.SkipToNext(f.groupID)
	testing.SetRealm(h.KeeperRealm)

	in, out := h.Execute(0, cur, f.groupID)
	f.roundIn = append(f.roundIn, in)
	f.roundOut = append(f.roundOut, out)

	h.Info(ufmt.Sprintf("%s round %d: %s sold, %s credited to orders", f.name, len(f.roundOut),
		h.Amount(in, f.inputToken), h.Amount(out, f.outputToken)))
}

// share is what an order selling ape per round is owed for rounds
// (from, to] of the fixture: ape * sum(floor(out * 2^128 / in)) / 2^128,
// rounded down, the contract's accumulator rule.
func share(f *fixture, ape int64, from int, to int) int64 {
	acc := u256.Zero()

	for i := from; i < to; i++ {
		delta := u256.MulDiv(u256.NewUint(uint64(f.roundOut[i])), q128, u256.NewUint(uint64(f.roundIn[i])))
		acc = u256.Zero().Add(acc, delta)
	}

	return int64(u256.MulDiv(acc, u256.NewUint(uint64(ape)), q128).Uint64())
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 1. FOO>BAR: order A (alice, 2000 per round) runs rounds 1-3 and stays unclaimed
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 2000 FOO per round, 3 rounds
//     order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 6000 FOO, next round at 1234567920
//     logs    : rounds 1-3
//     escrow  : 6000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 1, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 2 BAR
//     orders  : receive 1994 BAR, next round at 1234567980
//     escrow  : 4000 FOO, 1994 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] FOO>BAR round 1: 2000 FOO sold, 1994 BAR credited to orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 2, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 2 BAR
//     orders  : receive 1994 BAR, next round at 1234568040
//     escrow  : 2000 FOO, 3988 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] FOO>BAR round 2: 2000 FOO sold, 1994 BAR credited to orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1996
//     round   : 3, sold 2000 FOO, swap out 1996 BAR, router fee 2 BAR, execution fee 2 BAR
//     orders  : receive 1994 BAR, next round at 1234568100
//     escrow  : 0 FOO, 5982 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] FOO>BAR round 3: 2000 FOO sold, 1994 BAR credited to orders
// [INFO] Order #1 (A) after its last round
//     state   : claimable 5981 BAR, log rounds 1-3 kept until claimed, group idle
//
// [SCENARIO] 2. FOO>BAR: order B (bob, 1500 per round) restarts the idle group for rounds 4-5
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, interval 60s, slot offset 0, 1500 FOO per round, 2 rounds
//     order   : #2 in FOO>BAR:60:0, rounds 4-5, deposit 3000 FOO, next round at 1234568040
//     logs    : rounds 4-5
//     escrow  : 3000 FOO, 5982 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #2 (B) joined the idle group
//     state   : B claimable 0, A claimable 5981 BAR and debt unchanged
//
// [SCENARIO] 3. FOO>BAR: rounds 4-5 pay only B; A stays frozen
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1496
//     round   : 4, sold 1500 FOO, swap out 1496 BAR, router fee 2 BAR, execution fee 2 BAR
//     orders  : receive 1494 BAR, next round at 1234568100
//     escrow  : 1500 FOO, 7476 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] FOO>BAR round 4: 1500 FOO sold, 1494 BAR credited to orders
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1496
//     round   : 5, sold 1500 FOO, swap out 1496 BAR, router fee 2 BAR, execution fee 2 BAR
//     orders  : receive 1494 BAR, next round at 1234568160
//     escrow  : 0 FOO, 8970 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] FOO>BAR round 5: 1500 FOO sold, 1494 BAR credited to orders
// [INFO] GetClaimableAmount after round 5
//     result  : A 5981 BAR (rounds 1-3), B 2987 BAR (rounds 4-5)
//
// [SCENARIO] 4. FOO>BAR: A claims first, then B; each claim deletes only its own order and log
// [INFO] Claim order #1 by alice
//     paid    : 5981 BAR to alice, 5981 BAR claimed in total, completed
//     escrow  : 0 FOO, 2989 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] A: expected 5981 BAR, paid 5981 BAR
// [INFO] Claim order #2 by bob
//     paid    : 2987 BAR to bob, 2987 BAR claimed in total, completed
//     escrow  : 0 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] B: expected 2987 BAR, paid 2987 BAR
//
// [SCENARIO] 5. BAR>FOO: order A (alice, 2000 per round) runs rounds 1-3 and stays unclaimed
// [INFO] CreateOrder by alice
//     input   : BAR -> FOO, interval 60s, slot offset 0, 2000 BAR per round, 3 rounds
//     order   : #3 in BAR>FOO:60:0, rounds 1-3, deposit 6000 BAR, next round at 1234568100
//     logs    : rounds 1-3
//     escrow  : 0 FOO, 6002 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1997
//     round   : 1, sold 2000 BAR, swap out 1997 FOO, router fee 3 FOO, execution fee 2 FOO
//     orders  : receive 1995 FOO, next round at 1234568160
//     escrow  : 1995 FOO, 4002 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR>FOO round 1: 2000 BAR sold, 1995 FOO credited to orders
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1997
//     round   : 2, sold 2000 BAR, swap out 1997 FOO, router fee 2 FOO, execution fee 2 FOO
//     orders  : receive 1995 FOO, next round at 1234568220
//     escrow  : 3990 FOO, 2002 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR>FOO round 2: 2000 BAR sold, 1995 FOO credited to orders
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 2000, amountOutMin 1997
//     round   : 3, sold 2000 BAR, swap out 1997 FOO, router fee 2 FOO, execution fee 2 FOO
//     orders  : receive 1995 FOO, next round at 1234568280
//     escrow  : 5985 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR>FOO round 3: 2000 BAR sold, 1995 FOO credited to orders
// [INFO] Order #3 (A) after its last round
//     state   : claimable 5984 FOO, log rounds 1-3 kept until claimed, group idle
//
// [SCENARIO] 6. BAR>FOO: order B (bob, 1500 per round) restarts the idle group for rounds 4-5
// [INFO] CreateOrder by bob
//     input   : BAR -> FOO, interval 60s, slot offset 0, 1500 BAR per round, 2 rounds
//     order   : #4 in BAR>FOO:60:0, rounds 4-5, deposit 3000 BAR, next round at 1234568220
//     logs    : rounds 4-5
//     escrow  : 5985 FOO, 3002 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] Order #4 (B) joined the idle group
//     state   : B claimable 0, A claimable 5984 FOO and debt unchanged
//
// [SCENARIO] 7. BAR>FOO: rounds 4-5 pay only B; A stays frozen
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1497
//     round   : 4, sold 1500 BAR, swap out 1497 FOO, router fee 2 FOO, execution fee 2 FOO
//     orders  : receive 1495 FOO, next round at 1234568280
//     escrow  : 7480 FOO, 1502 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR>FOO round 4: 1500 BAR sold, 1495 FOO credited to orders
// [INFO] ExecuteGroup BAR>FOO:60:0 by keeper
//     input   : expectedAmountIn 1500, amountOutMin 1494
//     round   : 5, sold 1500 BAR, swap out 1494 FOO, router fee 2 FOO, execution fee 2 FOO
//     orders  : receive 1492 FOO, next round at 1234568340
//     escrow  : 8972 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] BAR>FOO round 5: 1500 BAR sold, 1492 FOO credited to orders
// [INFO] GetClaimableAmount after round 5
//     result  : A 5984 FOO (rounds 1-3), B 2986 FOO (rounds 4-5)
//
// [SCENARIO] 8. BAR>FOO: B claims first, then A; each claim deletes only its own order and log
// [INFO] Claim order #4 by bob
//     paid    : 2986 FOO to bob, 2986 FOO claimed in total, completed
//     escrow  : 5986 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] B: expected 2986 FOO, paid 2986 FOO
// [INFO] Claim order #3 by alice
//     paid    : 5984 FOO to alice, 5984 FOO claimed in total, completed
//     escrow  : 2 FOO, 2 BAR, pending execution fee 0 FOO / 0 BAR
// [INFO] A: expected 5984 FOO, paid 5984 FOO
//
// [SCENARIO] done
