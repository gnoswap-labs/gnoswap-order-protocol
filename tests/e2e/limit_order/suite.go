package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"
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

type suiteNode struct {
	cmd     *exec.Cmd
	done    chan struct{}
	waitErr error
	logs    *os.File
	stopped bool
}

func runSuite(ctx context.Context, root, baseState string, runs int, scenario string) (map[string]any, error) {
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
	if err := ensurePrivateDir(baseState); err != nil {
		return nil, fmt.Errorf("prepare suite state: %w", err)
	}
	startedAt := time.Now().UTC()
	summary := suiteSummary{ChainID: chainID, Scenario: scenario, Runs: runs, Passed: true, StartedAt: startedAt}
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
	if err := preparePOC(root, state); err != nil {
		return nil, err
	}
	listen, remote, err := freeLoopbackRPC()
	if err != nil {
		return nil, fmt.Errorf("allocate local RPC listener: %w", err)
	}
	cmd, err := nodeCommand(root, state, listen)
	if err != nil {
		return nil, err
	}
	node, err := startSuiteNode(cmd, filepath.Join(state, "node.log"))
	if err != nil {
		return nil, err
	}
	stopNode := true
	defer func() {
		if stopNode {
			_ = node.stop()
		}
	}()
	admin, err := newChain(remote, "", "test1")
	if err != nil {
		return nil, err
	}
	defer admin.Close()
	if err := waitSuiteNodeReady(ctx, node, admin); err != nil {
		return nil, err
	}
	if _, err := setupPOC(remote, root, state); err != nil {
		return nil, err
	}
	report, runErr := runScenario(ctx, scenario, remote, state)
	stopErr := node.stop()
	stopNode = false
	if runErr != nil || stopErr != nil {
		return report, errors.Join(runErr, stopErr)
	}
	if err := saveJSON(filepath.Join(state, "case.json"), report); err != nil {
		return report, err
	}
	return report, nil
}

func startSuiteNode(cmd *exec.Cmd, logPath string) (*suiteNode, error) {
	if err := os.MkdirAll(filepath.Dir(logPath), 0o700); err != nil {
		return nil, err
	}
	logs, err := os.OpenFile(logPath, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, err
	}
	cmd.Stdout, cmd.Stderr = logs, logs
	if err := cmd.Start(); err != nil {
		return nil, errors.Join(fmt.Errorf("start gnodev: %w", err), logs.Close())
	}
	node := &suiteNode{cmd: cmd, done: make(chan struct{}), logs: logs}
	go func() {
		node.waitErr = cmd.Wait()
		close(node.done)
	}()
	return node, nil

}

func (node *suiteNode) checkAlive() error {
	select {
	case <-node.done:
		return fmt.Errorf("gnodev exited before setup: %w", suiteNodeExitError(node.waitErr))
	default:
		return nil
	}
}

func (node *suiteNode) stop() error {
	if node.stopped {
		return nil
	}
	node.stopped = true
	var signalErr error
	if node.cmd.ProcessState == nil {
		signalErr = node.cmd.Process.Signal(syscall.SIGTERM)
		if errors.Is(signalErr, os.ErrProcessDone) {
			signalErr = nil
		}
	}
	var waitErr error
	select {
	case <-node.done:
		waitErr = node.waitErr
	case <-time.After(5 * time.Second):
		killErr := node.cmd.Process.Kill()
		<-node.done
		waitErr = errors.Join(killErr, node.waitErr, errors.New("gnodev did not stop gracefully"))
	}
	if waitErr != nil && strings.Contains(waitErr.Error(), "signal: terminated") {
		waitErr = nil
	}
	return errors.Join(signalErr, waitErr, node.logs.Close())
}

func suiteNodeExitError(err error) error {
	if err == nil {
		return errors.New("exit status 0")
	}
	return err
}

func waitSuiteNodeReady(ctx context.Context, node *suiteNode, chain *Chain) error {
	deadline := time.NewTimer(90 * time.Second)
	defer deadline.Stop()
	ticker := time.NewTicker(200 * time.Millisecond)
	defer ticker.Stop()
	for {
		if err := chain.CheckChain(); err == nil {
			if _, _, err := chain.Client.QueryAccount(chain.Address); err == nil {
				return nil
			}
		}
		if err := node.checkAlive(); err != nil {
			return fmt.Errorf("wait for gnodev readiness: %w", err)
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-deadline.C:
			return fmt.Errorf("gnodev did not become ready before timeout (see %s)", node.logs.Name())
		case <-ticker.C:
		}
	}
}

func containsString(values []string, target string) bool {
	return slices.Contains(values, target)
}
