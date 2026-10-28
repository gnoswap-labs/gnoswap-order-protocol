package scenarios

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/environment"
)

// runKeeperGuards runs single keeper scans (-once) at chosen moments to pin
// down how the keeper and the realm reject or isolate unsafe rounds:
//
//   - A keeper key without the DCA keeper role fails preflight and sends
//     nothing; a direct round from an account without the role reverts.
//   - A round whose minimum output the pool cannot meet reverts without
//     moving funds or leaving a router allowance.
//   - Without quotes (slippage 0), a batch holding a round no pool can fill
//     fails as a whole and is retried one group per transaction, so healthy
//     rounds still execute. Opposite directions of a pair never share a batch.
//   - With quotes, the keeper does not even send a round no pool can fill,
//     and sends it with a quoted minimum output once liquidity appears.
//   - A keeper scan racing a second keeper on the same due round lets
//     exactly one of them execute it.
func runKeeperGuards(ctx context.Context, h *harness) (map[string]any, error) {
	fooBar := orderSpec{inputToken: chainclient.FooToken, outputToken: chainclient.BarToken, interval: minute, amountPerExecution: 100_000, executionCount: 2}
	fooBaz := orderSpec{inputToken: chainclient.FooToken, outputToken: chainclient.BazToken, interval: minute, amountPerExecution: 100_000, executionCount: 2}
	barFoo := orderSpec{inputToken: chainclient.BarToken, outputToken: chainclient.FooToken, interval: minute, amountPerExecution: 80_000, executionCount: 1}
	groupFooBar, groupFooBaz, groupBarFoo := fooBar.groupID(), fooBaz.groupID(), barFoo.groupID()
	report := map[string]any{}

	// An unauthorized keeper key never gets past preflight.
	events, exitErr, err := h.keeperOnce(ctx, "rival", nil)
	if err != nil {
		return nil, err
	}
	if exitErr == nil || countEvents(events, "dca-keeper stopped", nil) != 1 ||
		!strings.Contains(lastEvent(events, "dca-keeper stopped").String("error"), "preflight") {
		return nil, fmt.Errorf("a keeper without the role passed preflight: exit=%v events=%v", exitErr, events)
	}
	if sequence, err := h.sequence(h.accounts.Rival); err != nil || sequence != 0 {
		return nil, fmt.Errorf("the unauthorized keeper sent transactions (sequence=%d err=%v)", sequence, err)
	}

	before, err := h.snapshot()
	if err != nil {
		return nil, err
	}
	var orders []trackedOrder
	for _, created := range []struct {
		owner *chainclient.Chain
		spec  orderSpec
	}{{h.alice, fooBar}, {h.bob, fooBaz}, {h.bob, barFoo}} {
		order, err := h.createOrder(created.owner, created.spec)
		if err != nil {
			return nil, err
		}
		orders = append(orders, order)
	}
	group, err := h.group(groupFooBar)
	if err != nil {
		return nil, err
	}
	slot1 := group.NextExecutionTimestamp
	if err := h.waitChainTime(ctx, slot1); err != nil {
		return nil, err
	}

	// Direct rounds the realm must reject without side effects.
	custodyBefore, err := h.custody()
	if err != nil {
		return nil, err
	}
	if _, err := h.callRejected(h.bob, "an account without the keeper role cannot run a round", errNotKeeper,
		chainclient.DCAPath, "ExecuteGroup", groupFooBar, "0", "0"); err != nil {
		return nil, err
	}
	if _, err := h.call(h.admin, "grant the DCA keeper role to a second keeper", chainclient.KeeperPath, "GrantRole", chainclient.DCAKeeperID, h.accounts.Rival); err != nil {
		return nil, err
	}
	if _, err := h.callRejected(h.rival, "a round whose minimum output the pool cannot meet reverts", errRouterSlippage,
		chainclient.DCAPath, "ExecuteGroup", groupBarFoo, "80000", "1000000"); err != nil {
		return nil, err
	}
	if _, err := h.callRejected(h.rival, "a round on the pair's only pool, without liquidity, reverts in the router", errRouterNoLiquidity,
		chainclient.DCAPath, "ExecuteGroup", groupFooBaz, "0", "0"); err != nil {
		return nil, err
	}
	custodyAfter, err := h.custody()
	if err != nil {
		return nil, err
	}
	if custodyAfter.Balances != custodyBefore.Balances || requireCleanCustody(custodyAfter) != nil {
		return nil, fmt.Errorf("rejected rounds moved DCA custody: before=%+v after=%+v", custodyBefore, custodyAfter)
	}
	for _, id := range []string{groupFooBar, groupFooBaz, groupBarFoo} {
		if group, err := h.group(id); err != nil || group.Round != 0 {
			return nil, fmt.Errorf("a rejected round advanced group %s: %+v (err=%v)", id, group, err)
		}
	}

	// Without quotes: the batch with the unfillable round fails and every
	// group is retried alone.
	events, exitErr, err = h.keeperOnce(ctx, "keeper", map[string]string{"KEEPER_SLIPPAGE_BPS": "0"})
	if err != nil {
		return nil, err
	}
	if exitErr == nil {
		return nil, errors.New("a keeper scan with a failed round must exit with an error")
	}
	if countEvents(events, "batch failed; retrying groups one by one", nil) != 1 ||
		countEvents(events, "round attempt failed; will retry", map[string]string{"group": groupFooBaz, "stage": "execute"}) != 1 {
		return nil, fmt.Errorf("the keeper did not isolate the unfillable round: %v", events)
	}
	executed := executedRounds(events)
	if len(executed) != 2 || executed[groupFooBar].String("tx") == "" || executed[groupBarFoo].String("tx") == "" ||
		executed[groupFooBar].String("tx") == executed[groupBarFoo].String("tx") {
		return nil, fmt.Errorf("the healthy rounds should execute in separate transactions: %v", executed)
	}
	report["batchFallback"] = events

	// With quotes: no transaction for a round no pool can fill.
	keeperSequence, err := h.sequence(h.accounts.Keeper)
	if err != nil {
		return nil, err
	}
	events, exitErr, err = h.keeperOnce(ctx, "keeper", nil)
	if err != nil {
		return nil, err
	}
	if exitErr == nil || countEvents(events, "round attempt failed; will retry", map[string]string{"group": groupFooBaz, "stage": "quote"}) != 1 ||
		!strings.Contains(lastEvent(events, "round attempt failed; will retry").String("error"), "no pool can fill") {
		return nil, fmt.Errorf("the keeper should refuse the unfillable round at the quote: exit=%v events=%v", exitErr, events)
	}
	if sequence, err := h.sequence(h.accounts.Keeper); err != nil || sequence != keeperSequence {
		return nil, fmt.Errorf("the keeper sent a transaction for an unfillable round (sequence %d -> %d, err=%v)", keeperSequence, sequence, err)
	}

	// Liquidity arrives: the next scan runs the round with a quoted minimum.
	now, err := h.now()
	if err != nil {
		return nil, err
	}
	mint, err := environment.MintLiquidity(h.admin, chainclient.BazToken, chainclient.FooToken, now)
	h.record(mint)
	if err != nil {
		return nil, err
	}
	quote, err := h.quote(groupFooBaz)
	if err != nil {
		return nil, err
	}
	if !quote.Executable || quote.SelectedPool == "" || quote.ExpectedAmountOut <= 0 {
		return nil, fmt.Errorf("the BAZ/FOO round should be quotable after the mint: %+v", quote)
	}
	events, exitErr, err = h.keeperOnce(ctx, "keeper", nil)
	if err != nil {
		return nil, err
	}
	if exitErr != nil {
		return nil, fmt.Errorf("the keeper scan after the mint failed: %w", exitErr)
	}
	executed = executedRounds(events)
	if len(executed) != 1 || executed[groupFooBaz].Int("amountOutMin") != quote.ExpectedAmountOut*(10_000-300)/10_000 {
		return nil, fmt.Errorf("the keeper should run only the BAZ/FOO round with a 3%% quoted minimum of %d: %v", quote.ExpectedAmountOut, executed)
	}

	// Round 2: a keeper scan races a direct round from the second keeper.
	if group, err = h.group(groupFooBar); err != nil {
		return nil, err
	}
	if err := h.waitChainTime(ctx, group.NextExecutionTimestamp); err != nil {
		return nil, err
	}
	var (
		wg       sync.WaitGroup
		rivalTx  chainclient.TxResult
		rivalErr error
	)
	wg.Add(1)
	go func() {
		defer wg.Done()
		rivalTx, rivalErr = h.rival.CallReceipt(chainclient.DCAPath, "ExecuteGroup", groupFooBar, "0", "0")
		rivalTx.Operation = "a second keeper races the keeper scan"
		h.record(rivalTx)
	}()
	events, exitErr, err = h.keeperOnce(ctx, "keeper", nil)
	wg.Wait()
	if err != nil || rivalErr != nil {
		return nil, errors.Join(err, rivalErr)
	}
	if exitErr != nil {
		return nil, fmt.Errorf("the racing keeper scan failed: %w", exitErr)
	}
	if !rivalTx.Success && !strings.Contains(rivalTx.Log, errNotExecutable) {
		return nil, fmt.Errorf("the second keeper lost the race with an unexpected error: %s", rivalTx.Log)
	}
	keeperRan := executedRounds(events)[groupFooBar].String("tx") != ""
	if keeperRan == rivalTx.Success {
		return nil, fmt.Errorf("exactly one keeper must run round 2 (keeper=%v second=%v)", keeperRan, rivalTx.Success)
	}
	if group, err = h.group(groupFooBar); err != nil || group.Round != 2 {
		return nil, fmt.Errorf("the raced group should be at round 2 exactly: %+v (err=%v)", group, err)
	}
	report["raceWinner"] = map[bool]string{true: "keeper", false: "second keeper"}[keeperRan]

	// The BAZ/FOO round ran late, so its next slot honors the minimum gap;
	// keep scanning at its slots until it finishes.
	for attempt := 0; attempt < 3; attempt++ {
		if group, err = h.group(groupFooBaz); err != nil {
			return nil, err
		}
		if group.Round == 2 {
			break
		}
		if err := h.waitChainTime(ctx, group.NextExecutionTimestamp); err != nil {
			return nil, err
		}
		if events, exitErr, err = h.keeperOnce(ctx, "keeper", nil); err != nil || exitErr != nil {
			return nil, fmt.Errorf("the BAZ/FOO round-2 scan failed: %w", errors.Join(err, exitErr))
		}
	}
	if group.Round != 2 {
		return nil, fmt.Errorf("the BAZ/FOO group did not finish: %+v", group)
	}

	// Both two-round groups ended; anyone may deliver what is left.
	for _, id := range []string{groupFooBar, groupFooBaz} {
		if _, err := h.call(h.bob, "Bob delivers the remaining output of "+id, chainclient.DCAPath, "ClaimGroupOrders", id, "0", "50"); err != nil {
			return nil, err
		}
	}

	s, err := h.settle(orders, "")
	if err != nil {
		return nil, err
	}
	for _, check := range []struct {
		group   string
		amounts []int64
	}{{groupFooBar, []int64{100_000, 100_000}}, {groupFooBaz, []int64{100_000, 100_000}}, {groupBarFoo, []int64{80_000}}} {
		if err := requireRoundAmounts(s.Rounds[check.group], check.group, check.amounts...); err != nil {
			return nil, err
		}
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
	report["settlement"] = s
	report["before"], report["after"] = before, after
	return report, nil
}
