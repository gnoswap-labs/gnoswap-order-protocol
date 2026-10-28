package scenarios

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/environment"
)

type suiteCaseReport struct {
	Run       int            `json:"run"`
	Scenario  string         `json:"scenario"`
	StatePath string         `json:"statePath"`
	NodeLog   string         `json:"nodeLog"`
	Passed    bool           `json:"passed"`
	Error     string         `json:"error,omitempty"`
	Report    map[string]any `json:"report,omitempty"`
}

type suiteSummary struct {
	ChainID    string            `json:"chainId"`
	Scenario   string            `json:"scenario"`
	Runs       int               `json:"runs"`
	Passed     bool              `json:"passed"`
	Cases      []suiteCaseReport `json:"cases"`
	StartedAt  time.Time         `json:"startedAt"`
	FinishedAt time.Time         `json:"finishedAt"`
}

func RunSuite(ctx context.Context, root, baseState string, runs int, scenario string) (map[string]any, error) {
	if runs <= 0 {
		return nil, fmt.Errorf("suite runs must be positive")
	}
	selected := []string{scenario}
	if scenario == "all" {
		selected = scenarioNames
	}
	if !containsString(scenarioNames, scenario) && scenario != "all" {
		return nil, fmt.Errorf("unknown suite scenario %q", scenario)
	}
	baseState, err := filepath.Abs(baseState)
	if err != nil {
		return nil, fmt.Errorf("resolve suite state: %w", err)
	}
	if err := environment.EnsurePrivateDir(baseState); err != nil {
		return nil, fmt.Errorf("prepare suite state: %w", err)
	}
	startedAt := time.Now().UTC()
	summary := suiteSummary{ChainID: chainclient.ChainID, Scenario: scenario, Runs: runs, Passed: true, StartedAt: startedAt}
	summary.Cases = make([]suiteCaseReport, 0, runs*len(selected))
	var caseErrors []error
	for run := range runs {
		for _, name := range selected {
			if err := ctx.Err(); err != nil {
				caseErrors = append(caseErrors, err)
				summary.Passed = false
				break
			}
			state := filepath.Join(baseState, fmt.Sprintf("run-%03d", run+1), name)
			caseReport := suiteCaseReport{Run: run + 1, Scenario: name, StatePath: state, NodeLog: filepath.Join(state, "node.log")}
			report, err := runSuiteCase(ctx, root, state, name)
			if err != nil {
				caseReport.Error = err.Error()
				caseErrors = append(caseErrors, fmt.Errorf("run %d scenario %s: %w", run+1, name, err))
				summary.Passed = false
			} else {
				caseReport.Report = report
				caseReport.Passed = true
			}
			summary.Cases = append(summary.Cases, caseReport)
			if err := saveJSON(filepath.Join(baseState, "suite.json"), suiteSummary{ChainID: summary.ChainID, Scenario: summary.Scenario, Runs: summary.Runs, Passed: summary.Passed, Cases: summary.Cases, StartedAt: summary.StartedAt, FinishedAt: time.Now().UTC()}); err != nil {
				caseErrors = append(caseErrors, err)
				summary.Passed = false
			}
		}
		if ctx.Err() != nil {
			break
		}
	}
	summary.FinishedAt = time.Now().UTC()
	if err := saveJSON(filepath.Join(baseState, "suite.json"), summary); err != nil {
		caseErrors = append(caseErrors, err)
		summary.Passed = false
	}
	if len(caseErrors) != 0 {
		return map[string]any{"suite": summary}, errors.Join(caseErrors...)
	}
	return map[string]any{"suite": summary}, nil
}

func runSuiteCase(ctx context.Context, root, state, scenario string) (map[string]any, error) {
	node, err := environment.PrepareScenario(ctx, root, state)
	if err != nil {
		return nil, err
	}
	defer node.Stop()

	report, runErr := Run(ctx, scenario, node.Remote, state)
	stopErr := node.Stop()
	if runErr != nil || stopErr != nil {
		return report, errors.Join(runErr, stopErr)
	}
	if err := saveJSON(filepath.Join(state, "case.json"), report); err != nil {
		return report, err
	}
	return report, nil
}

func containsString(values []string, target string) bool {
	return slices.Contains(values, target)
}
