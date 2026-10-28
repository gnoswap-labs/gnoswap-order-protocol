package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

type liveBookKeeper struct {
	cmd     *exec.Cmd
	decoder *json.Decoder
	logs    *os.File
	output  *os.File
	passes  [][]Fill
	stopped bool
}

func startBookKeeper(ctx context.Context, remote, state string) (*liveBookKeeper, error) {
	binary, err := os.Executable()
	if err != nil {
		return nil, err
	}
	logs, err := os.OpenFile(filepath.Join(state, "keeper.log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, err
	}
	output, err := os.OpenFile(filepath.Join(state, "keeper-stdout.log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, errors.Join(err, logs.Close())
	}
	cmd := exec.CommandContext(ctx, binary, "keeper", "--remote", remote,
		"--home", filepath.Join(state, "keys"), "--key", "keeper", "--interval", "1s")
	cmd.Stderr = logs
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, errors.Join(err, logs.Close(), output.Close())
	}
	if err := cmd.Start(); err != nil {
		return nil, errors.Join(err, logs.Close(), output.Close())
	}
	return &liveBookKeeper{cmd: cmd, decoder: json.NewDecoder(io.TeeReader(stdout, output)), logs: logs, output: output, passes: make([][]Fill, 0)}, nil
}

func (k *liveBookKeeper) nextPass() ([]Fill, error) {
	var fills []Fill
	if err := k.decoder.Decode(&fills); err != nil {
		return nil, fmt.Errorf("live keeper stopped before reporting a pass: %w (see %s)", err, k.logs.Name())
	}
	k.passes = append(k.passes, fills)
	return fills, nil
}

func (k *liveBookKeeper) awaitFills(ids ...uint64) ([]Fill, error) {
	pending := make(map[uint64]bool, len(ids))
	for _, id := range ids {
		pending[id] = true
	}
	all := make([]Fill, 0, len(ids))
	deadline := time.NewTimer(time.Minute)
	defer deadline.Stop()
	for len(pending) != 0 {
		pass := make(chan struct {
			fills []Fill
			err   error
		}, 1)
		go func() {
			fills, err := k.nextPass()
			pass <- struct {
				fills []Fill
				err   error
			}{fills: fills, err: err}
		}()
		select {
		case result := <-pass:
			if result.err != nil {
				return all, result.err
			}
			for _, fill := range result.fills {
				if !pending[fill.OrderID] {
					return all, fmt.Errorf("live keeper filled unexpected order %d while waiting for %v", fill.OrderID, ids)
				}
				delete(pending, fill.OrderID)
				all = append(all, fill)
			}
		case <-deadline.C:
			return all, fmt.Errorf("live keeper did not fill orders %v before timeout", ids)
		}
	}
	return all, nil
}

func (k *liveBookKeeper) awaitIdle() error {
	fills, err := k.nextPass()
	if err != nil {
		return err
	}
	if len(fills) != 0 {
		return fmt.Errorf("live keeper executed orders while an idle pass was required: %+v", fills)
	}
	return nil
}

func (k *liveBookKeeper) stop() error {
	if k.stopped {
		return nil
	}
	k.stopped = true
	var signalErr error
	if k.cmd.ProcessState == nil {
		signalErr = k.cmd.Process.Signal(syscall.SIGTERM)
	}
	waitErr := k.cmd.Wait()
	closeErr := errors.Join(k.logs.Close(), k.output.Close())
	if errors.Is(waitErr, os.ErrProcessDone) || (waitErr != nil && strings.Contains(waitErr.Error(), "signal: terminated")) {
		waitErr = nil
	}
	return errors.Join(signalErr, waitErr, closeErr)
}
