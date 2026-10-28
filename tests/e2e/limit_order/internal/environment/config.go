package environment

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"
)

const (
	pocTokenFoo   = chainclient.FooPath
	pocTokenBar   = chainclient.BarPath
	pocGNS        = "gno.land/r/gnoswap/gns"
	pocPool       = "gno.land/r/gnoswap/pool"
	pocPosition   = "gno.land/r/gnoswap/position"
	pocQ96        = "79228162514264337593543950336"
	pocAmount     = "1000000000"
	OrderLifetime = int64(3600)
)

const pocPaths = "gno.land/p/nt/bptree/v0,gno.land/p/nt/bptree/rotree/v0," +
	"gno.land/p/nt/ufmt/v0,gno.land/p/onbloc/json/v0,gno.land/p/nt/ownable/v0," +
	"gno.land/p/nt/grc20/v0,gno.land/p/nt/grc721/v0,gno.land/r/sys/users," +
	"gno.land/r/gnoland/wugnot,gno.land/r/nt/grc20reg/v0,gno.land/r/onbloc/foo," +
	"gno.land/r/onbloc/bar,gno.land/p/gnoswap/uint256/v1,gno.land/p/gnoswap/int256/v1," +
	"gno.land/p/gnoswap/gnsmath/v1,gno.land/p/gnoswap/store/v1," +
	"gno.land/p/gnoswap/version_manager/v1,gno.land/p/gnoswap/utils/v1," +
	"gno.land/p/gnoswap/order/access/manager/v0,gno.land/r/gnoswap/access/v1," +
	"gno.land/r/gnoswap/rbac/v1,gno.land/r/gnoswap/common,gno.land/r/gnoswap/common/v1," +
	"gno.land/r/gnoswap/halt/v1,gno.land/r/gnoswap/order/keeper," +
	"gno.land/r/gnoswap/order/halt,gno.land/r/gnoswap/referral/v1," +
	"gno.land/r/gnoswap/gns,gno.land/r/gnoswap/gnft,gno.land/r/gnoswap/gov/xgns," +
	"gno.land/r/gnoswap/emission,gno.land/r/gnoswap/protocol_fee," +
	"gno.land/r/gnoswap/protocol_fee/v1,gno.land/r/gnoswap/pool," +
	"gno.land/r/gnoswap/position,gno.land/r/gnoswap/router," +
	"gno.land/r/gnoswap/pool/v1,gno.land/r/gnoswap/position/v1," +
	"gno.land/r/gnoswap/router/v1," +
	"gno.land/p/gnoswap/order/limit/v0,gno.land/r/gnoswap/order/limit," +
	"gno.land/r/gnoswap/order/limit/impl/v0"

func Prepare(root, state string) error {
	root, state, err := resolvePOCPaths(root, state)
	if err != nil {
		return err
	}
	if err := EnsurePrivateDir(state); err != nil {
		return fmt.Errorf("prepare E2E state directory: %w", err)
	}
	keyHome := filepath.Join(state, "keys")
	if err := EnsurePrivateDir(keyHome); err != nil {
		return fmt.Errorf("prepare E2E key directory: %w", err)
	}
	if err := EnsurePrivateDir(filepath.Join(keyHome, "data")); err != nil {
		return fmt.Errorf("prepare E2E key database directory: %w", err)
	}
	workspace := filepath.Join(state, "workspace")
	if err := EnsurePrivateDir(workspace); err != nil {
		return fmt.Errorf("prepare E2E workspace: %w", err)
	}
	if err := WriteAtomicFile(filepath.Join(workspace, "gnowork.toml"), nil, 0o600); err != nil {
		return fmt.Errorf("create isolated Gno workspace: %w", err)
	}
	if _, err := os.Stat(filepath.Join(root, "tmp", "gno", "go.mod")); err != nil {
		return fmt.Errorf("local Gno checkout is not prepared: %w", err)
	}
	if err := prepareAccounts(state); err != nil {
		return err
	}
	return nil
}

func NodeCommand(root, state, listen string) (*exec.Cmd, error) {
	root, state, err := resolvePOCPaths(root, state)
	if err != nil {
		return nil, err
	}
	host, _, err := net.SplitHostPort(listen)
	ip := net.ParseIP(host)
	if err != nil || ip == nil || !ip.IsLoopback() {
		return nil, fmt.Errorf("E2E node must bind loopback only, got %q", listen)
	}
	ids, err := ReadAccounts(state)
	if err != nil {
		return nil, err
	}
	binary := filepath.Join(root, "tmp", "bin", "gnodev")
	if info, err := os.Stat(binary); err != nil || !info.Mode().IsRegular() {
		return nil, fmt.Errorf("local gnodev binary is not available at %q", binary)
	}
	workspace := filepath.Join(state, "workspace")
	args := []string{
		"local", "-C", workspace,
		"-home", filepath.Join(state, "keys"),
		"-root", filepath.Join(root, "tmp", "gno"),
		"-chain-id", chainclient.ChainID,
		"-interactive=false", "-no-web", "-no-watch",
		"-empty-blocks",
		"-node-rpc-listener", listen,
		"-max-gas", "10000000000",
		"-paths", pocPaths,
	}
	for _, address := range []string{ids.Alice, ids.Keeper} {
		args = append(args, "-add-account", address+"=10000000000000ugnot")
	}
	return exec.Command(binary, args...), nil
}

func resolvePOCPaths(root, state string) (string, string, error) {
	root, err := filepath.Abs(root)
	if err != nil {
		return "", "", fmt.Errorf("resolve repository root: %w", err)
	}
	state, err = filepath.Abs(state)
	if err != nil {
		return "", "", fmt.Errorf("resolve E2E state directory: %w", err)
	}
	rootInfo, err := os.Stat(root)
	if err != nil || !rootInfo.IsDir() {
		return "", "", fmt.Errorf("repository root %q is not a directory", root)
	}
	return strings.TrimSuffix(root, string(filepath.Separator)), strings.TrimSuffix(state, string(filepath.Separator)), nil
}
