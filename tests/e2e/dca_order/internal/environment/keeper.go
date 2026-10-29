package environment

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
)

// KeeperOptions selects one run of the external gnoswap-order-service
// dca-keeper binary.
type KeeperOptions struct {
	// Name labels the log files, e.g. "keeper" or "once-2".
	Name string
	// Signer is the account whose mnemonic the keeper derives its key from.
	Signer string
	// Once runs a single scan (-once) instead of the polling loop.
	Once bool
	// Env overrides configuration keys through the keeper's own
	// environment binding, e.g. KEEPER_SLIPPAGE_BPS=0.
	Env map[string]string
}

// KeeperEvent is one JSON log record of the keeper.
type KeeperEvent struct {
	Level  string         `json:"level"`
	Msg    string         `json:"msg"`
	Fields map[string]any `json:"fields"`
}

// String returns a field as text, or "" when it is absent.
func (e KeeperEvent) String(key string) string {
	switch value := e.Fields[key].(type) {
	case string:
		return value
	case float64:
		return fmt.Sprintf("%.0f", value)
	case nil:
		return ""
	default:
		return fmt.Sprint(value)
	}
}

// Int returns a numeric field.
func (e KeeperEvent) Int(key string) int64 {
	if value, ok := e.Fields[key].(float64); ok {
		return int64(value)
	}
	return -1
}

// KeeperProcess is a running or finished keeper process whose JSON logs are
// parsed as they are written.
type KeeperProcess struct {
	name    string
	cmd     *exec.Cmd
	logPath string
	mu      sync.Mutex
	events  []KeeperEvent
	changed chan struct{}
	done    chan struct{}
	waitErr error
	stopped bool
}

// The keeper runs each round at slot + delay, moved by a random offset in
// [-early, +late] so the time cannot be predicted. The window is shortened
// (the keeper's local overlay values) so a one-minute DCA interval leaves
// room for several observations per slot.
const (
	ExecutionDelaySeconds = 6
	ExecutionEarlySeconds = 4
	ExecutionLateSeconds  = 5
	PollIntervalSeconds   = 2
)

// keeperConfig is the keeper's YAML for the isolated chain: one process with
// the in-memory job queue, short polling and retry delays, and the
// production claim cadence of three rounds.
const keeperConfig = `log_level: info
chain:
  rpc_url: %q
  chain_id: %q
contracts:
  dca: %q
  keeper: %q
  halt: %q
signer:
  account: 0
  index: 0
tx:
  gas_price: 0.001ugnot
  max_gas: 2000000000
  estimate_gas: true
  gas_adjust: 1.3
  max_deposit: 10000000ugnot
keeper:
  poll_interval_seconds: %d
  page_size: 50
  retry_base_seconds: 2
  retry_max_seconds: 8
  execution_delay_seconds: %d
  execution_early_seconds: %d
  execution_late_seconds: %d
  slippage_bps: 300
  pairs: []
  dry_run: false
claim:
  every_rounds: 3
  page_size: 50
  max_pages: 20
queue:
  driver: memory
`

// StartKeeper starts the keeper binary against the run's node.
func StartKeeper(ctx context.Context, binary, remote, state string, opts KeeperOptions) (*KeeperProcess, error) {
	if info, err := os.Stat(binary); err != nil || !info.Mode().IsRegular() {
		return nil, fmt.Errorf("dca-keeper binary is not available at %q", binary)
	}
	dir := filepath.Join(state, "keeper")
	if err := EnsurePrivateDir(dir); err != nil {
		return nil, err
	}
	configPath := filepath.Join(dir, "config.yaml")
	config := fmt.Sprintf(keeperConfig, remote, chainclient.ChainID, chainclient.DCAPath, chainclient.KeeperPath, chainclient.HaltPath,
		PollIntervalSeconds, ExecutionDelaySeconds, ExecutionEarlySeconds, ExecutionLateSeconds)
	if err := WriteAtomicFile(configPath, []byte(config), 0o600); err != nil {
		return nil, fmt.Errorf("write keeper config: %w", err)
	}
	args := []string{"-config", configPath}
	if opts.Once {
		args = append(args, "-once")
	}
	cmd := exec.CommandContext(ctx, binary, args...)
	cmd.Dir = dir
	// A minimal environment: no inherited ENV/CONFIG_PATH/KEEPER_* values
	// can leak into the keeper's configuration binding.
	cmd.Env = []string{
		"PATH=" + os.Getenv("PATH"),
		"HOME=" + dir,
		"DCA_KEEPER_MNEMONIC_FILE=" + MnemonicPath(state, opts.Signer),
	}
	for key, value := range opts.Env {
		cmd.Env = append(cmd.Env, key+"="+value)
	}
	logPath := filepath.Join(state, opts.Name+".log")
	logs, err := os.OpenFile(logPath, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, err
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		return nil, errors.Join(err, logs.Close())
	}
	cmd.Stdout = logs
	if err := cmd.Start(); err != nil {
		return nil, errors.Join(fmt.Errorf("start dca-keeper: %w", err), logs.Close())
	}
	k := &KeeperProcess{name: opts.Name, cmd: cmd, logPath: logPath, changed: make(chan struct{}), done: make(chan struct{})}
	go func() {
		k.consume(io.TeeReader(stderr, logs))
		k.waitErr = cmd.Wait()
		_ = logs.Close()
		close(k.done)
	}()
	return k, nil
}

// RunKeeperOnce runs one keeper scan to completion. exitErr is the keeper's
// own failure (a failed round or a refused preflight); err is a harness
// failure.
func RunKeeperOnce(ctx context.Context, binary, remote, state string, opts KeeperOptions) (events []KeeperEvent, exitErr error, err error) {
	opts.Once = true
	ctx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	k, err := StartKeeper(ctx, binary, remote, state, opts)
	if err != nil {
		return nil, nil, err
	}
	select {
	case <-k.done:
	case <-ctx.Done():
		<-k.done
		return k.Events(), nil, fmt.Errorf("keeper %s did not finish one scan: %w (see %s)", opts.Name, ctx.Err(), k.logPath)
	}
	return k.Events(), k.waitErr, nil
}

func (k *KeeperProcess) consume(stderr io.Reader) {
	scanner := bufio.NewScanner(stderr)
	scanner.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		var record map[string]any
		if json.Unmarshal(scanner.Bytes(), &record) != nil {
			continue
		}
		event := KeeperEvent{Fields: record}
		event.Level, _ = record["level"].(string)
		event.Msg, _ = record["msg"].(string)
		k.mu.Lock()
		k.events = append(k.events, event)
		close(k.changed)
		k.changed = make(chan struct{})
		k.mu.Unlock()
	}
}

// Events returns the records logged so far.
func (k *KeeperProcess) Events() []KeeperEvent {
	k.mu.Lock()
	defer k.mu.Unlock()
	return append([]KeeperEvent(nil), k.events...)
}

// WaitFor returns the first record, from the start of the log, matching
// match. It fails when the keeper exits or the timeout passes first.
func (k *KeeperProcess) WaitFor(ctx context.Context, timeout time.Duration, what string, match func(KeeperEvent) bool) (KeeperEvent, error) {
	return k.WaitLog(ctx, timeout, what, func(events []KeeperEvent) (KeeperEvent, bool) {
		for _, event := range events {
			if match(event) {
				return event, true
			}
		}
		return KeeperEvent{}, false
	})
}

// WaitLog waits until find locates a record in the whole log so far.
func (k *KeeperProcess) WaitLog(ctx context.Context, timeout time.Duration, what string, find func([]KeeperEvent) (KeeperEvent, bool)) (KeeperEvent, error) {
	deadline := time.NewTimer(timeout)
	defer deadline.Stop()
	for {
		k.mu.Lock()
		event, ok := find(k.events)
		changed := k.changed
		k.mu.Unlock()
		if ok {
			return event, nil
		}
		select {
		case <-changed:
		case <-k.done:
			if event, ok := find(k.Events()); ok {
				return event, nil
			}
			return KeeperEvent{}, fmt.Errorf("keeper %s exited (%v) before %s (see %s)", k.name, k.waitErr, what, k.logPath)
		case <-deadline.C:
			return KeeperEvent{}, fmt.Errorf("keeper %s did not log %s within %s (see %s)", k.name, what, timeout, k.logPath)
		case <-ctx.Done():
			return KeeperEvent{}, ctx.Err()
		}
	}
}

// Alive reports whether the process is still running.
func (k *KeeperProcess) Alive() bool {
	select {
	case <-k.done:
		return false
	default:
		return true
	}
}

// Stop terminates a polling keeper.
func (k *KeeperProcess) Stop() error {
	if k.stopped {
		return nil
	}
	k.stopped = true
	if k.Alive() {
		_ = k.cmd.Process.Signal(syscall.SIGTERM)
	}
	select {
	case <-k.done:
	case <-time.After(10 * time.Second):
		_ = k.cmd.Process.Kill()
		<-k.done
		return fmt.Errorf("keeper %s did not stop gracefully", k.name)
	}
	if k.waitErr != nil && !strings.Contains(k.waitErr.Error(), "signal: terminated") {
		return fmt.Errorf("keeper %s exited with %w (see %s)", k.name, k.waitErr, k.logPath)
	}
	return nil
}

// LogPath is the keeper's log file.
func (k *KeeperProcess) LogPath() string { return k.logPath }
