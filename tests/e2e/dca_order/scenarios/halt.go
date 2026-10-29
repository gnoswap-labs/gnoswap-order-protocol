package scenarios

import (
	"context"
	"fmt"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/environment"
)

// runHalt drives the order halt realm under a live polling keeper:
//
//   - After round 1, a DCA execute halt stops new orders but not claims.
//     The keeper sees no due group and sends nothing through the next slot
//     and its whole randomized execution window.
//   - A withdraw halt on every target ("all") blocks claims, cancels,
//     ClaimGroupOrders and even an authorized direct round. A new order is
//     still accepted (CreateOrder checks only the execute halt) but its group
//     is not listed or run while withdrawals are halted.
//   - Halting only "limit" leaves DCA running: once the DCA halts lift, the
//     keeper runs the overdue round late, the schedule keeps its slot cadence
//     with the minimum gap, and the order created during the halt executes.
func runHalt(ctx context.Context, h *harness) (map[string]any, error) {
	main := orderSpec{inputToken: chainclient.FooToken, outputToken: chainclient.BarToken, interval: minute, amountPerExecution: 100_000, executionCount: 3}
	late := orderSpec{inputToken: chainclient.BarToken, outputToken: chainclient.FooToken, interval: minute, amountPerExecution: 50_000, executionCount: 1}
	groupA, groupB := main.groupID(), late.groupID()
	setHalted := func(target, operation, value string) error {
		_, err := h.call(h.admin, fmt.Sprintf("set %s %s halt to %s", target, operation, value), chainclient.HaltPath, "SetHalted", target, operation, value)
		return err
	}
	if _, err := h.call(h.admin, "grant the DCA keeper role to a second keeper", chainclient.KeeperPath, "GrantRole", chainclient.DCAKeeperID, h.accounts.Rival); err != nil {
		return nil, err
	}

	before, err := h.snapshot()
	if err != nil {
		return nil, err
	}
	aliceOrder, err := h.createOrder(h.alice, main)
	if err != nil {
		return nil, err
	}
	orders := []trackedOrder{aliceOrder}
	keeper, err := h.startKeeper(ctx)
	if err != nil {
		return nil, err
	}
	if _, _, err := h.keeperRound(ctx, keeper, groupA, 1, 100*time.Second); err != nil {
		return nil, err
	}

	// Execute halt: no rounds and no new deposits, but owners may withdraw.
	if err := setHalted("dca", "execute", "true"); err != nil {
		return nil, err
	}
	haltedSequence, err := h.sequence(h.accounts.Keeper)
	if err != nil {
		return nil, err
	}
	if _, err := h.callRejected(h.bob, "Bob cannot create an order while DCA execution is halted", errHalted, chainclient.DCAPath, "CreateOrder", late.args()...); err != nil {
		return nil, err
	}
	if _, err := h.call(h.alice, "Alice claims while only execution is halted", chainclient.DCAPath, "Claim", formatUint(aliceOrder.id)); err != nil {
		return nil, err
	}
	group, err := h.group(groupA)
	if err != nil {
		return nil, err
	}
	slot2 := group.NextExecutionTimestamp
	// Past the latest time the keeper could draw for the round, plus a poll.
	idleUntil := slot2 + environment.ExecutionDelaySeconds + environment.ExecutionLateSeconds + environment.PollIntervalSeconds + 3
	if err := h.waitChainTime(ctx, idleUntil); err != nil {
		return nil, err
	}
	if err := h.requireIdleWhileHalted(groupA, 1, haltedSequence, "execute halt"); err != nil {
		return nil, err
	}

	// Withdraw halt on every target, with the DCA execute halt lifted:
	// withdrawals, deposits and rounds all stop.
	if err := setHalted("all", "withdraw", "true"); err != nil {
		return nil, err
	}
	if err := setHalted("dca", "execute", "false"); err != nil {
		return nil, err
	}
	for _, rejected := range []struct {
		signer   *chainclient.Chain
		what     string
		function string
		args     []string
	}{
		{h.alice, "Alice cannot claim under a withdraw halt", "Claim", []string{formatUint(aliceOrder.id)}},
		{h.alice, "Alice cannot cancel under a withdraw halt", "CancelOrder", []string{formatUint(aliceOrder.id)}},
		{h.bob, "nobody can claim group orders under a withdraw halt", "ClaimGroupOrders", []string{groupA, "0", "50"}},
		{h.rival, "an authorized keeper cannot run a round under a withdraw halt", "ExecuteGroup", []string{groupA, "0", "0"}},
	} {
		if _, err := h.callRejected(rejected.signer, rejected.what, errHalted, chainclient.DCAPath, rejected.function, rejected.args...); err != nil {
			return nil, err
		}
	}
	bobOrder, err := h.createOrder(h.bob, late)
	if err != nil {
		return nil, fmt.Errorf("a withdraw halt alone must not block new orders: %w", err)
	}
	orders = append(orders, bobOrder)
	if err := h.requireIdleWhileHalted(groupA, 1, haltedSequence, "withdraw halt on all targets"); err != nil {
		return nil, err
	}

	// Halting only Limit leaves DCA running.
	for _, operation := range []string{"execute", "withdraw"} {
		if err := setHalted("limit", operation, "true"); err != nil {
			return nil, err
		}
	}
	if err := setHalted("all", "withdraw", "false"); err != nil {
		return nil, err
	}
	custody, err := h.custody()
	if err != nil {
		return nil, err
	}
	if custody.Halt["dcaExecute"] || custody.Halt["dcaWithdraw"] || !custody.Halt["limitExecute"] || !custody.Halt["limitWithdraw"] {
		return nil, fmt.Errorf("unexpected halt switches after lifting DCA: %v", custody.Halt)
	}
	a2, _, err := h.keeperRound(ctx, keeper, groupA, 2, 30*time.Second)
	if err != nil {
		return nil, err
	}
	a3, _, err := h.keeperRound(ctx, keeper, groupA, 3, 3*time.Minute)
	if err != nil {
		return nil, err
	}
	if _, err := h.keeperClaim(ctx, keeper, groupA, a3.TxHash, 30*time.Second); err != nil {
		return nil, err
	}
	b1, _, err := h.keeperRound(ctx, keeper, groupB, 1, 2*time.Minute)
	if err != nil {
		return nil, err
	}
	if _, err := h.keeperClaim(ctx, keeper, groupB, b1.TxHash, 30*time.Second); err != nil {
		return nil, err
	}
	if err := keeper.Stop(); err != nil {
		return nil, err
	}

	s, err := h.settle(orders, h.accounts.Keeper)
	if err != nil {
		return nil, err
	}
	round2 := s.Rounds[groupA][1]
	if round2.TxHash != a2.TxHash || round2.Scheduled != slot2 || round2.Executed <= idleUntil {
		return nil, fmt.Errorf("round 2 should run late at the slot it missed (%d): %+v", slot2, round2)
	}
	if outcome := s.Outcomes[aliceOrder.id]; outcome.Payouts != 2 || !outcome.Completed {
		return nil, fmt.Errorf("Alice's order should be paid by her claim and the keeper's final claim: %+v", outcome)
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
	offsets, err := requireExecutionWindow(keeper, s.Rounds)
	if err != nil {
		return nil, err
	}
	if err := requireNoKeeperFailures(keeper); err != nil {
		return nil, err
	}
	return map[string]any{"settlement": s, "before": before, "after": after, "missedSlot": slot2, "executionOffsets": offsets}, nil
}

// requireIdleWhileHalted checks that a due group stays unexecuted, is not
// listed or quoted as executable, and the keeper sent no transaction.
func (h *harness) requireIdleWhileHalted(groupID string, round uint64, keeperSequence uint64, halt string) error {
	group, err := h.group(groupID)
	if err != nil {
		return err
	}
	if group.Round != round || group.Now < group.NextExecutionTimestamp {
		return fmt.Errorf("under the %s the group should be due and stay at round %d: %+v", halt, round, group)
	}
	executable, err := h.executable()
	if err != nil {
		return err
	}
	if len(executable) != 0 {
		return fmt.Errorf("under the %s groups are still listed as executable: %v", halt, executable)
	}
	quote, err := h.quote(groupID)
	if err != nil {
		return err
	}
	if quote.Executable {
		return fmt.Errorf("under the %s the quote still reports executable: %+v", halt, quote)
	}
	sequence, err := h.sequence(h.accounts.Keeper)
	if err != nil {
		return err
	}
	if sequence != keeperSequence {
		return fmt.Errorf("the keeper sent %d transactions under the %s", sequence-keeperSequence, halt)
	}
	return nil
}
