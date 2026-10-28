package main

import (
	"context"
	"fmt"
	"path/filepath"
)

type scenarioDefinition struct {
	name string
	run  func(context.Context, *scenarioHarness) (map[string]any, error)
}

var scenarioRegistry = [...]scenarioDefinition{
	{name: "conditional-book", run: runConditionalBookScenario},
	{name: "full-fill", run: runFullFillScenario},
	{name: "multi-fill", run: runMultiFillScenario},
	{name: "partial-cancel", run: runPartialCancelScenario},
	{name: "expired-refund", run: runExpiredRefundScenario},
	{name: "minimum-net", run: runMinimumNetScenario},
	{name: "unauthorized", run: runUnauthorizedScenario},
	{name: "keeper-races", run: runKeeperRacesScenario},
	{name: "shared-custody", run: runSharedCustodyScenario},
}

var scenarioNames = func() []string {
	names := make([]string, len(scenarioRegistry))
	for index, scenario := range scenarioRegistry {
		names[index] = scenario.name
	}
	return names
}()

func runScenario(ctx context.Context, name, remote, state string) (map[string]any, error) {
	state, err := filepath.Abs(state)
	if err != nil {
		return nil, fmt.Errorf("resolve scenario state: %w", err)
	}
	h, err := newScenarioHarness(remote, state)
	if err != nil {
		return nil, err
	}
	defer h.close()

	var run func(context.Context, *scenarioHarness) (map[string]any, error)
	for _, scenario := range scenarioRegistry {
		if scenario.name == name {
			run = scenario.run
			break
		}
	}
	if run == nil {
		return nil, fmt.Errorf("unknown limit-order scenario %q", name)
	}

	report, err := run(ctx, h)
	if err != nil {
		_ = saveTransactions(filepath.Join(state, "transactions.json"), h.transactions)
		return nil, fmt.Errorf("scenario %s: %w", name, err)
	}
	report["scenario"] = name
	report["passed"] = true
	report["chainId"] = chainID
	report["accounts"] = map[string]string{"alice": h.accounts.Alice, "bob": h.accounts.Bob, "keeper": h.accounts.Keeper, "admin": h.admin.Address.String()}
	report["transactions"] = h.transactions
	if err := saveJSON(filepath.Join(state, "report.json"), report); err != nil {
		return nil, err
	}
	if err := saveTransactions(filepath.Join(state, "transactions.json"), h.transactions); err != nil {
		return nil, err
	}
	return report, nil
}
