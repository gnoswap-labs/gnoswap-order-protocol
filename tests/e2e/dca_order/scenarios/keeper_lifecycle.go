package scenarios

import (
	"context"
	"fmt"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
)

// runKeeperLifecycle runs the polling keeper over one-minute groups and a
// two-minute group with a one-minute slot offset:
//
//   - FOO->BAR (Alice 100000x4, Alice 40000x3) and BAR->FOO (Bob 70000x2) start
//     on the same minute slot. Each round runs at its own randomized time
//     after the slot, in a transaction of its own.
//   - After round 1 Alice cancels the 40000x3 order, Bob joins FOO->BAR with
//     500x2, and Bob claims his BAR->FOO order himself.
//   - The keeper claims after every third round and after any round that
//     ends orders, so owners are paid without claiming.
//   - The two-minute group runs only on its odd-minute slot.
//
// Every round and payout is replayed from receipts with the contract's
// arithmetic, and owner, realm and protocol fee balances must match exactly.
func runKeeperLifecycle(ctx context.Context, h *harness) (map[string]any, error) {
	if _, err := h.call(h.admin, "allow a two-minute interval", chainclient.DCAPath, "AddAllowedInterval", "120"); err != nil {
		return nil, err
	}
	if _, err := h.call(h.admin, "split the two-minute interval into one-minute slots", chainclient.DCAPath, "SetSlotStep", "120", "60"); err != nil {
		return nil, err
	}
	sellFoo := orderSpec{inputToken: chainclient.FooToken, outputToken: chainclient.BarToken, interval: minute, amountPerExecution: 100_000, executionCount: 4}
	cancelled := orderSpec{inputToken: chainclient.FooToken, outputToken: chainclient.BarToken, interval: minute, amountPerExecution: 40_000, executionCount: 3}
	joiner := orderSpec{inputToken: chainclient.FooToken, outputToken: chainclient.BarToken, interval: minute, amountPerExecution: 50_000, executionCount: 2}
	sellBar := orderSpec{inputToken: chainclient.BarToken, outputToken: chainclient.FooToken, interval: minute, amountPerExecution: 70_000, executionCount: 2}
	offset := orderSpec{inputToken: chainclient.FooToken, outputToken: chainclient.BarToken, interval: 2 * minute, slotOffset: minute, amountPerExecution: 60_000, executionCount: 2}
	groupA, groupB, groupC := sellFoo.groupID(), sellBar.groupID(), offset.groupID()

	before, err := h.snapshot()
	if err != nil {
		return nil, err
	}
	var orders []trackedOrder
	for _, created := range []struct {
		owner *chainclient.Chain
		spec  orderSpec
	}{{h.alice, sellFoo}, {h.alice, cancelled}, {h.bob, sellBar}, {h.alice, offset}} {
		order, err := h.createOrder(created.owner, created.spec)
		if err != nil {
			return nil, err
		}
		orders = append(orders, order)
	}
	aliceMain, aliceCancelled, bobSellBar, aliceOffset := orders[0], orders[1], orders[2], orders[3]

	group, err := h.group(groupA)
	if err != nil {
		return nil, err
	}
	if group.OrderAmount != 140_000 || group.NextExecutionTimestamp%minute != 0 || group.NextExecutionTimestamp < group.Now ||
		group.NextExecutionTimestamp > group.Now+minute {
		return nil, fmt.Errorf("FOO->BAR group does not wait for its next minute slot with both orders: %+v", group)
	}
	if group, err = h.group(groupC); err != nil {
		return nil, err
	}
	if group.NextExecutionTimestamp%(2*minute) != minute {
		return nil, fmt.Errorf("two-minute group is not scheduled on its odd-minute slot: %+v", group)
	}

	keeper, err := h.startKeeper(ctx)
	if err != nil {
		return nil, err
	}
	roundTimeout := 100 * time.Second

	// Round 1: both directions of the pair, one transaction each.
	a1, _, err := h.keeperRound(ctx, keeper, groupA, 1, roundTimeout)
	if err != nil {
		return nil, err
	}
	b1, _, err := h.keeperRound(ctx, keeper, groupB, 1, 30*time.Second)
	if err != nil {
		return nil, err
	}
	if a1.TxHash == b1.TxHash {
		return nil, fmt.Errorf("opposite directions of one pair shared transaction %s", a1.TxHash)
	}

	// Between rounds 1 and 2: owners act on their own orders.
	if _, err := h.callRejected(h.bob, "Bob cannot cancel Alice's order", errNotOrderOwner, chainclient.DCAPath, "CancelOrder", formatUint(aliceMain.id)); err != nil {
		return nil, err
	}
	if _, err := h.call(h.alice, "Alice cancels her 40000x3 order after one round", chainclient.DCAPath, "CancelOrder", formatUint(aliceCancelled.id)); err != nil {
		return nil, err
	}
	bobJoiner, err := h.createOrder(h.bob, joiner)
	if err != nil {
		return nil, err
	}
	if bobJoiner.startRound != 1 {
		return nil, fmt.Errorf("an order joining after round 1 starts at round %d", bobJoiner.startRound)
	}
	orders = append(orders, bobJoiner)
	if _, err := h.call(h.bob, "Bob claims his BAR->FOO output himself", chainclient.DCAPath, "Claim", formatUint(bobSellBar.id)); err != nil {
		return nil, err
	}
	if group, err = h.group(groupA); err != nil {
		return nil, err
	}
	if group.OrderAmount != 150_000 || group.Round != 1 {
		return nil, fmt.Errorf("FOO->BAR group after the cancel and the join: %+v", group)
	}

	// Round 2 ends Bob's BAR->FOO order: the keeper claims that group.
	if _, _, err := h.keeperRound(ctx, keeper, groupA, 2, roundTimeout); err != nil {
		return nil, err
	}
	b2, _, err := h.keeperRound(ctx, keeper, groupB, 2, 30*time.Second)
	if err != nil {
		return nil, err
	}
	if _, err := h.keeperClaim(ctx, keeper, groupB, b2.TxHash, 30*time.Second); err != nil {
		return nil, err
	}
	// Round 3 is a claim round and ends Bob's joining order.
	a3, _, err := h.keeperRound(ctx, keeper, groupA, 3, roundTimeout)
	if err != nil {
		return nil, err
	}
	if _, err := h.keeperClaim(ctx, keeper, groupA, a3.TxHash, 30*time.Second); err != nil {
		return nil, err
	}
	if order, err := h.order(aliceMain.id); err != nil || order == nil || order.ClaimableAmount != 0 {
		return nil, fmt.Errorf("Alice's order after the round-3 claim should be active with nothing claimable: %+v (err=%v)", order, err)
	}
	// Round 4 ends Alice's order.
	a4, _, err := h.keeperRound(ctx, keeper, groupA, 4, roundTimeout)
	if err != nil {
		return nil, err
	}
	if _, err := h.keeperClaim(ctx, keeper, groupA, a4.TxHash, 30*time.Second); err != nil {
		return nil, err
	}
	// The two-minute group finishes on its second odd-minute slot.
	c2, _, err := h.keeperRound(ctx, keeper, groupC, 2, 3*time.Minute)
	if err != nil {
		return nil, err
	}
	if _, err := h.keeperClaim(ctx, keeper, groupC, c2.TxHash, 30*time.Second); err != nil {
		return nil, err
	}
	if err := keeper.Stop(); err != nil {
		return nil, err
	}

	s, err := h.settle(orders, h.accounts.Keeper)
	if err != nil {
		return nil, err
	}
	for _, check := range []struct {
		group   string
		amounts []int64
	}{{groupA, []int64{140_000, 150_000, 150_000, 100_000}}, {groupB, []int64{70_000, 70_000}}, {groupC, []int64{60_000, 60_000}}} {
		if err := requireRoundAmounts(s.Rounds[check.group], check.group, check.amounts...); err != nil {
			return nil, err
		}
	}
	for _, r := range s.Rounds[groupC] {
		if r.Scheduled%(2*minute) != minute {
			return nil, fmt.Errorf("two-minute group ran round %d at slot %d", r.Round, r.Scheduled)
		}
	}
	if outcome := s.Outcomes[aliceCancelled.id]; outcome.Status != "CANCELLED" || outcome.Refunded != 80_000 {
		return nil, fmt.Errorf("cancelled order outcome: %+v", outcome)
	}
	if outcome := s.Outcomes[aliceMain.id]; outcome.Payouts != 2 || !outcome.Completed {
		return nil, fmt.Errorf("Alice's 4-round order should be paid by the round-3 and round-4 claims: %+v", outcome)
	}
	if outcome := s.Outcomes[bobSellBar.id]; outcome.Payouts != 2 || !outcome.Completed {
		return nil, fmt.Errorf("Bob's BAR->FOO order should be paid by his claim and the keeper's: %+v", outcome)
	}
	for _, order := range orders {
		if outcome := s.Outcomes[order.id]; !outcome.Completed {
			return nil, fmt.Errorf("order %d did not close: %+v", order.id, outcome)
		}
	}
	if err := h.requireClosed(orders); err != nil {
		return nil, err
	}
	after, err := h.snapshot()
	if err != nil {
		return nil, err
	}
	if err := h.requireSettled(before, after, s); err != nil {
		return nil, err
	}
	if err := requireOwnTransactions(s.Rounds); err != nil {
		return nil, err
	}
	offsets, err := requireExecutionWindow(keeper, s.Rounds)
	if err != nil {
		return nil, err
	}
	if len(offsets) != 8 {
		return nil, fmt.Errorf("keeper logged %d executed rounds, expected 8", len(offsets))
	}
	if err := requireNoKeeperFailures(keeper); err != nil {
		return nil, err
	}
	_ = aliceOffset
	return map[string]any{"settlement": s, "before": before, "after": after, "executionOffsets": offsets}, nil
}
