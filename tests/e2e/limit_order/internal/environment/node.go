package environment

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"
)

// Node owns one isolated node process and RPC endpoint.
type Node struct {
	Remote  string
	cmd     *exec.Cmd
	done    chan struct{}
	waitErr error
	logs    *os.File
	stopped bool
}

// PrepareScenario starts a fresh chain and installs the funded, authorized contracts.
func PrepareScenario(ctx context.Context, root, state string) (*Node, error) {
	if err := Prepare(root, state); err != nil {
		return nil, err
	}
	listen, remote, err := freeLoopbackRPC()
	if err != nil {
		return nil, fmt.Errorf("allocate local RPC listener: %w", err)
	}
	cmd, err := NodeCommand(root, state, listen)
	if err != nil {
		return nil, err
	}
	node, err := startNode(cmd, filepath.Join(state, "node.log"))
	if err != nil {
		return nil, err
	}
	node.Remote = remote
	ready := false
	defer func() {
		if !ready {
			_ = node.Stop()
		}
	}()
	admin, err := chainclient.New(remote, "", "test1")
	if err != nil {
		return nil, err
	}
	defer admin.Close()
	if err := waitNodeReady(ctx, node, admin); err != nil {
		return nil, err
	}
	if _, err := Setup(remote, root, state); err != nil {
		return nil, err
	}
	ready = true
	return node, nil
}

func startNode(cmd *exec.Cmd, logPath string) (*Node, error) {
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
	node := &Node{cmd: cmd, done: make(chan struct{}), logs: logs}
	go func() {
		node.waitErr = cmd.Wait()
		close(node.done)
	}()
	return node, nil
}

func (node *Node) checkAlive() error {
	select {
	case <-node.done:
		return fmt.Errorf("gnodev exited before setup: %w", nodeExitError(node.waitErr))
	default:
		return nil
	}
}

func (node *Node) Stop() error {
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

func nodeExitError(err error) error {
	if err == nil {
		return errors.New("exit status 0")
	}
	return err
}

func waitNodeReady(ctx context.Context, node *Node, chain *chainclient.Chain) error {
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

func freeLoopbackRPC() (listen, remote string, err error) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", "", err
	}
	address := listener.Addr().String()
	if err := listener.Close(); err != nil {
		return "", "", err
	}
	return address, "http://" + address, nil
}
