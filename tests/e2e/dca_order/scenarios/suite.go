package scenarios

import (
	"context"
	"errors"
	"fmt"
	"log"
	"path/filepath"
	"strings"
	"sync"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/environment"
)

type caseReport struct {
	Scenario   string         `json:"scenario"`
	StatePath  string         `json:"statePath"`
	Passed     bool           `json:"passed"`
	Error      string         `json:"error,omitempty"`
	StartedAt  time.Time      `json:"startedAt"`
	FinishedAt time.Time      `json:"finishedAt"`
	Report     map[string]any `json:"report,omitempty"`
}

type suiteSummary struct {
	ChainID    string       `json:"chainId"`
	Scenario   string       `json:"scenario"`
	Passed     bool         `json:"passed"`
	Cases      []caseReport `json:"cases"`
	StartedAt  time.Time    `json:"startedAt"`
	FinishedAt time.Time    `json:"finishedAt"`
}

// RunSuite runs the selected scenarios concurrently, each on a fresh chain
// with its own keeper, so the suite takes as long as its longest scenario.
func RunSuite(ctx context.Context, root, baseState, keeperBinary, selection string, timeout time.Duration) (suiteSummary, error) {
	selected, err := selectScenarios(selection)
	if err != nil {
		return suiteSummary{}, err
	}
	baseState, err = filepath.Abs(baseState)
	if err != nil {
		return suiteSummary{}, fmt.Errorf("resolve suite state: %w", err)
	}
	if err := environment.EnsurePrivateDir(baseState); err != nil {
		return suiteSummary{}, fmt.Errorf("prepare suite state: %w", err)
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	summary := suiteSummary{ChainID: chainclient.ChainID, Scenario: selection, Passed: true, StartedAt: time.Now().UTC()}
	summary.Cases = make([]caseReport, len(selected))
	var wg sync.WaitGroup
	for index, scenario := range selected {
		wg.Add(1)
		go func() {
			defer wg.Done()
			state := filepath.Join(baseState, scenario.name)
			result := caseReport{Scenario: scenario.name, StatePath: state, StartedAt: time.Now().UTC()}
			log.Printf("scenario %s: starting", scenario.name)
			report, err := runCase(ctx, root, state, keeperBinary, scenario)
			result.FinishedAt = time.Now().UTC()
			result.Report = report
			if err != nil {
				result.Error = err.Error()
				log.Printf("scenario %s: FAIL after %s: %v", scenario.name, result.FinishedAt.Sub(result.StartedAt).Round(time.Second), err)
			} else {
				result.Passed = true
				log.Printf("scenario %s: PASS in %s", scenario.name, result.FinishedAt.Sub(result.StartedAt).Round(time.Second))
			}
			summary.Cases[index] = result
		}()
	}
	wg.Wait()
	summary.FinishedAt = time.Now().UTC()
	var failures []error
	for _, result := range summary.Cases {
		if !result.Passed {
			summary.Passed = false
			failures = append(failures, fmt.Errorf("scenario %s: %s", result.Scenario, result.Error))
		}
	}
	if err := saveJSON(filepath.Join(baseState, "suite.json"), summary); err != nil {
		failures = append(failures, err)
	}
	return summary, errors.Join(failures...)
}

func splitList(value string) []string {
	var items []string
	for _, item := range strings.Split(value, ",") {
		if item = strings.TrimSpace(item); item != "" {
			items = append(items, item)
		}
	}
	return items
}
