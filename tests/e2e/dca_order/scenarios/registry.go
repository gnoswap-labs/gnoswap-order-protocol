package scenarios

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"slices"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/environment"
)

type scenarioDefinition struct {
	name string
	run  func(context.Context, *harness) (map[string]any, error)
}

// scenarioRegistry is the single list of scenarios for dispatch, suite
// selection and CLI help. Each runs on its own chain, concurrently.
var scenarioRegistry = [...]scenarioDefinition{
	{name: "keeper-lifecycle", run: runKeeperLifecycle},
	{name: "halt", run: runHalt},
	{name: "keeper-guards", run: runKeeperGuards},
}

// Names returns the registered scenario names.
func Names() []string {
	names := make([]string, len(scenarioRegistry))
	for index, scenario := range scenarioRegistry {
		names[index] = scenario.name
	}
	return names
}

func lookup(name string) (scenarioDefinition, error) {
	for _, scenario := range scenarioRegistry {
		if scenario.name == name {
			return scenario, nil
		}
	}
	return scenarioDefinition{}, fmt.Errorf("unknown DCA scenario %q (known: %v)", name, Names())
}

func selectScenarios(selection string) ([]scenarioDefinition, error) {
	if selection == "all" {
		return scenarioRegistry[:], nil
	}
	var selected []scenarioDefinition
	for _, name := range splitList(selection) {
		scenario, err := lookup(name)
		if err != nil {
			return nil, err
		}
		if !slices.ContainsFunc(selected, func(s scenarioDefinition) bool { return s.name == name }) {
			selected = append(selected, scenario)
		}
	}
	if len(selected) == 0 {
		return nil, errors.New("no scenario selected")
	}
	return selected, nil
}

// runCase starts a fresh chain, sets it up, and runs one scenario on it.
func runCase(ctx context.Context, root, state, keeperBinary string, scenario scenarioDefinition) (map[string]any, error) {
	node, err := environment.StartNode(ctx, root, state)
	if err != nil {
		return nil, err
	}
	defer node.Stop()
	if _, err := environment.Setup(node.Remote, root, state); err != nil {
		return nil, err
	}
	h, err := newHarness(node.Remote, state, keeperBinary)
	if err != nil {
		return nil, err
	}
	report, runErr := scenario.run(ctx, h)
	closeErr := h.close()
	saveErr := environment.SaveTransactions(filepath.Join(state, "transactions.json"), h.receipts())
	if err := errors.Join(runErr, closeErr, saveErr); err != nil {
		return report, err
	}
	report["scenario"] = scenario.name
	report["chainId"] = chainclient.ChainID
	report["accounts"] = h.accounts
	report["transactionCount"] = len(h.receipts())
	if err := saveJSON(filepath.Join(state, "report.json"), report); err != nil {
		return report, err
	}
	return report, errors.Join(node.Stop())
}
