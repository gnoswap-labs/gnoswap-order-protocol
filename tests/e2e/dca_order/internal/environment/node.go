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

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
)

// nodePaths are the packages gnodev loads at genesis: GnoSwap, the test
// tokens, and the order realms linked into tmp/gno/examples by setup.
const nodePaths = "gno.land/p/nt/bptree/v0,gno.land/p/nt/ufmt/v0,gno.land/p/onbloc/json/v0," +
	"gno.land/p/nt/ownable/v0,gno.land/p/nt/grc20/v0,gno.land/p/nt/grc721/v0," +
	"gno.land/r/sys/users,gno.land/r/gnoland/wugnot,gno.land/r/nt/grc20reg/v0," +
	"gno.land/r/onbloc/foo,gno.land/r/onbloc/bar,gno.land/r/onbloc/baz," +
	"gno.land/p/gnoswap/uint256/v1,gno.land/p/gnoswap/int256/v1,gno.land/p/gnoswap/gnsmath/v1," +
	"gno.land/p/gnoswap/store/v1,gno.land/p/gnoswap/version_manager/v1,gno.land/p/gnoswap/utils/v1," +
	"gno.land/r/gnoswap/access/v1,gno.land/r/gnoswap/rbac/v1,gno.land/r/gnoswap/common," +
	"gno.land/r/gnoswap/common/v1,gno.land/r/gnoswap/referral/v1," +
	"gno.land/r/gnoswap/gns,gno.land/r/gnoswap/gnft,gno.land/r/gnoswap/gov/xgns,gno.land/r/gnoswap/emission," +
	"gno.land/r/gnoswap/protocol_fee,gno.land/r/gnoswap/protocol_fee/v1," +
	"gno.land/r/gnoswap/pool,gno.land/r/gnoswap/position,gno.land/r/gnoswap/router," +
	"gno.land/r/gnoswap/pool/v1,gno.land/r/gnoswap/position/v1,gno.land/r/gnoswap/router/v1," +
	"gno.land/p/gnoswap/order/access/manager/v0,gno.land/r/gnoswap/order/keeper," +
	"gno.land/p/gnoswap/order/dca/v0,gno.land/r/gnoswap/order/halt," +
	"gno.land/r/gnoswap/order/dca,gno.land/r/gnoswap/order/dca/impl/v0"

// Node owns one isolated gnodev process and its loopback RPC endpoint.
type Node struct {
	Remote  string
	cmd     *exec.Cmd
	done    chan struct{}
	waitErr error
	logs    *os.File
	stopped bool
}

// StartNode creates the run's keys and starts a fresh chain funding them.
func StartNode(ctx context.Context, root, state string) (*Node, error) {
	if err := prepareState(root, state); err != nil {
		return nil, err
	}
	ids, err := ReadAccounts(state)
	if err != nil {
		return nil, err
	}
	binary := filepath.Join(root, "tmp", "bin", "gnodev")
	if info, err := os.Stat(binary); err != nil || !info.Mode().IsRegular() {
		return nil, fmt.Errorf("local gnodev binary is not available at %q", binary)
	}
	listen, remote, err := freeLoopbackRPC()
	if err != nil {
		return nil, fmt.Errorf("allocate local RPC listener: %w", err)
	}
	args := []string{
		"local", "-C", filepath.Join(state, "workspace"),
		"-home", filepath.Join(state, "keys"),
		"-root", filepath.Join(root, "tmp", "gno"),
		"-chain-id", chainclient.ChainID,
		"-interactive=false", "-no-web", "-no-watch",
		"-empty-blocks",
		"-node-rpc-listener", listen,
		"-max-gas", "10000000000",
		"-paths", nodePaths,
	}
	for _, name := range accountNames {
		args = append(args, "-add-account", ids.byName(name)+"=10000000000000ugnot")
	}
	node, err := startNode(exec.Command(binary, args...), filepath.Join(state, "node.log"))
	if err != nil {
		return nil, err
	}
	node.Remote = remote
	admin, err := chainclient.New(remote, "", "test1")
	if err != nil {
		return nil, errors.Join(err, node.Stop())
	}
	defer admin.Close()
	if err := waitNodeReady(ctx, node, admin); err != nil {
		return nil, errors.Join(err, node.Stop())
	}
	return node, nil
}

func prepareState(root, state string) error {
	if _, err := os.Stat(filepath.Join(root, "tmp", "gno", "go.mod")); err != nil {
		return fmt.Errorf("local Gno checkout is not prepared: %w", err)
	}
	for _, dir := range []string{state, filepath.Join(state, "keys"), filepath.Join(state, "keys", "data"), filepath.Join(state, "secrets"), filepath.Join(state, "workspace")} {
		if err := EnsurePrivateDir(dir); err != nil {
			return fmt.Errorf("prepare E2E state directory %s: %w", dir, err)
		}
	}
	if err := WriteAtomicFile(filepath.Join(state, "workspace", "gnowork.toml"), nil, 0o600); err != nil {
		return fmt.Errorf("create isolated Gno workspace: %w", err)
	}
	return prepareAccounts(state)
}

func startNode(cmd *exec.Cmd, logPath string) (*Node, error) {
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

func waitNodeReady(ctx context.Context, node *Node, chain *chainclient.Chain) error {
	deadline := time.NewTimer(3 * time.Minute)
	defer deadline.Stop()
	ticker := time.NewTicker(250 * time.Millisecond)
	defer ticker.Stop()
	for {
		if err := chain.CheckChain(); err == nil {
			if _, _, err := chain.Client.QueryAccount(chain.Address); err == nil {
				return nil
			}
		}
		select {
		case <-node.done:
			return fmt.Errorf("gnodev exited before it became ready: %v (see %s)", node.waitErr, node.logs.Name())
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
