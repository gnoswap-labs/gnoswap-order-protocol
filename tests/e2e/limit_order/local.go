package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/gnolang/gno/tm2/pkg/crypto"
	"github.com/gnolang/gno/tm2/pkg/crypto/keys"
	keyclient "github.com/gnolang/gno/tm2/pkg/crypto/keys/client"
)

const (
	pocTokenFoo = fooPath
	pocTokenBar = barPath
	pocGNS      = "gno.land/r/gnoswap/gns"
	pocPool     = "gno.land/r/gnoswap/pool"
	pocPosition = "gno.land/r/gnoswap/position"
	pocQ96      = "79228162514264337593543950336"
	pocAmount   = "1000000000"
	pocLifetime = int64(3600)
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

type pocAccounts struct {
	Alice  string `json:"alice"`
	Keeper string `json:"keeper"`
	Bob    string `json:"bob"`
}

func preparePOC(root, state string) error {
	root, state, err := resolvePOCPaths(root, state)
	if err != nil {
		return err
	}
	if err := ensurePrivateDir(state); err != nil {
		return fmt.Errorf("prepare E2E state directory: %w", err)
	}
	keyHome := filepath.Join(state, "keys")
	if err := ensurePrivateDir(keyHome); err != nil {
		return fmt.Errorf("prepare E2E key directory: %w", err)
	}
	if err := ensurePrivateDir(filepath.Join(keyHome, "data")); err != nil {
		return fmt.Errorf("prepare E2E key database directory: %w", err)
	}
	workspace := filepath.Join(state, "workspace")
	if err := ensurePrivateDir(workspace); err != nil {
		return fmt.Errorf("prepare E2E workspace: %w", err)
	}
	if err := writeAtomicFile(filepath.Join(workspace, "gnowork.toml"), nil, 0o600); err != nil {
		return fmt.Errorf("create isolated Gno workspace: %w", err)
	}
	if _, err := os.Stat(filepath.Join(root, "tmp", "gno", "go.mod")); err != nil {
		return fmt.Errorf("local Gno checkout is not prepared: %w", err)
	}
	if err := preparePOCAccounts(state); err != nil {
		return err
	}
	return nil
}

func preparePOCAccounts(state string) error {
	keyHome := filepath.Join(state, "keys")
	accountsPath := filepath.Join(state, "accounts.json")
	if info, err := os.Lstat(accountsPath); err == nil {
		if !info.Mode().IsRegular() {
			return fmt.Errorf("accounts file %q is not regular", accountsPath)
		}
		ids, err := readPOCAccountsLegacy(state)
		if err != nil {
			return err
		}
		keybase, err := keys.NewKeyBaseFromDir(keyHome)
		if err != nil {
			return fmt.Errorf("open E2E keybase: %w", err)
		}
		defer keybase.CloseDB()
		if err := validatePOCKey(keybase, "alice", ids.Alice); err != nil {
			return err
		}
		if err := validatePOCKey(keybase, "keeper", ids.Keeper); err != nil {
			return err
		}
		bob, err := ensurePOCKey(keybase, "bob")
		if err != nil {
			return err
		}
		if ids.Bob != "" {
			if err := validatePOCKey(keybase, "bob", ids.Bob); err != nil {
				return err
			}
		} else {
			if bob == ids.Alice || bob == ids.Keeper {
				return errors.New("Alice, keeper, and Bob keys must be distinct")
			}
			ids.Bob = bob
			if err := savePOCAccounts(accountsPath, ids); err != nil {
				return fmt.Errorf("migrate E2E account addresses: %w", err)
			}
		}
		return os.Chmod(accountsPath, 0o600)
	} else if !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("inspect accounts file: %w", err)
	}

	keybase, err := keys.NewKeyBaseFromDir(keyHome)
	if err != nil {
		return fmt.Errorf("open E2E keybase: %w", err)
	}
	defer keybase.CloseDB()
	alice, err := ensurePOCKey(keybase, "alice")
	if err != nil {
		return err
	}
	keeper, err := ensurePOCKey(keybase, "keeper")
	if err != nil {
		return err
	}
	bob, err := ensurePOCKey(keybase, "bob")
	if err != nil {
		return err
	}
	if alice == keeper || alice == bob || keeper == bob {
		return errors.New("Alice, keeper, and Bob keys must be distinct")
	}
	return savePOCAccounts(accountsPath, pocAccounts{Alice: alice, Keeper: keeper, Bob: bob})
}

func ensurePOCKey(keybase keys.Keybase, name string) (string, error) {
	exists, err := keybase.HasByName(name)
	if err != nil {
		return "", fmt.Errorf("check E2E key %q: %w", name, err)
	}
	var info keys.Info
	if exists {
		info, err = keybase.GetByName(name)
		if err != nil {
			return "", fmt.Errorf("load E2E key %q: %w", name, err)
		}
	} else {
		mnemonic, err := keyclient.GenerateMnemonic(256)
		if err != nil {
			return "", fmt.Errorf("generate local E2E key material for %q: %w", name, err)
		}
		info, err = keybase.CreateAccount(name, mnemonic, "", "", 0, 0)
		mnemonic = ""
		if err != nil {
			return "", fmt.Errorf("create local E2E key %q: %w", name, err)
		}
	}
	if info.GetType() != keys.TypeLocal {
		return "", fmt.Errorf("E2E key %q must be locally stored", name)
	}
	return info.GetAddress().String(), nil
}

func validatePOCKey(keybase keys.Keybase, name, expectedAddress string) error {
	address, err := crypto.AddressFromBech32(expectedAddress)
	if err != nil || address.String() != expectedAddress {
		return fmt.Errorf("accounts file has invalid public address for %q", name)
	}
	info, err := keybase.GetByName(name)
	if err != nil {
		return fmt.Errorf("accounts file references missing local key %q", name)
	}
	if info.GetType() != keys.TypeLocal || info.GetAddress() != address {
		return fmt.Errorf("accounts file address does not match local key %q", name)
	}
	return nil
}

func readPOCAccounts(state string) (pocAccounts, error) {
	ids, err := readPOCAccountsFile(state)
	if err != nil {
		return pocAccounts{}, err
	}
	if ids.Bob == "" {
		return pocAccounts{}, errors.New("accounts file has no Bob address")
	}
	return ids, nil
}

func readPOCAccountsLegacy(state string) (pocAccounts, error) {
	return readPOCAccountsFile(state)
}

func readPOCAccountsFile(state string) (pocAccounts, error) {
	path := filepath.Join(state, "accounts.json")
	info, err := os.Lstat(path)
	if err != nil {
		return pocAccounts{}, fmt.Errorf("inspect accounts file: %w", err)
	}
	if !info.Mode().IsRegular() {
		return pocAccounts{}, fmt.Errorf("accounts file %q is not regular", path)
	}
	file, err := os.Open(path)
	if err != nil {
		return pocAccounts{}, fmt.Errorf("open accounts file: %w", err)
	}
	defer file.Close()
	var ids pocAccounts
	decoder := json.NewDecoder(file)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&ids); err != nil {
		return pocAccounts{}, fmt.Errorf("decode accounts file: %w", err)
	}
	var extra any
	if err := decoder.Decode(&extra); !errors.Is(err, io.EOF) {
		if err == nil {
			return pocAccounts{}, errors.New("accounts file has trailing JSON")
		}
		return pocAccounts{}, fmt.Errorf("decode accounts file trailer: %w", err)
	}
	if ids.Alice == "" || ids.Keeper == "" || ids.Alice == ids.Keeper ||
		(ids.Bob != "" && (ids.Bob == ids.Alice || ids.Bob == ids.Keeper)) {
		return pocAccounts{}, errors.New("accounts file must contain distinct Alice and keeper addresses, and a distinct Bob address when present")
	}
	addresses := map[string]string{"alice": ids.Alice, "keeper": ids.Keeper}
	if ids.Bob != "" {
		addresses["bob"] = ids.Bob
	}
	for name, address := range addresses {
		parsed, err := crypto.AddressFromBech32(address)
		if err != nil || parsed.String() != address {
			return pocAccounts{}, fmt.Errorf("accounts file has invalid public address for %q", name)
		}
	}
	return ids, nil
}

func savePOCAccounts(path string, ids pocAccounts) error {
	data, err := json.MarshalIndent(ids, "", "  ")
	if err != nil {
		return fmt.Errorf("encode public E2E addresses: %w", err)
	}
	return writeAtomicFile(path, append(data, '\n'), 0o600)
}

func nodeCommand(root, state, listen string) (*exec.Cmd, error) {
	root, state, err := resolvePOCPaths(root, state)
	if err != nil {
		return nil, err
	}
	host, _, err := net.SplitHostPort(listen)
	ip := net.ParseIP(host)
	if err != nil || ip == nil || !ip.IsLoopback() {
		return nil, fmt.Errorf("E2E node must bind loopback only, got %q", listen)
	}
	ids, err := readPOCAccounts(state)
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
		"-chain-id", chainID,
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

func setupPOC(remote, root, state string) ([]TxResult, error) {
	root, state, err := resolvePOCPaths(root, state)
	if err != nil {
		return nil, err
	}
	ids, err := readPOCAccounts(state)
	if err != nil {
		return nil, err
	}
	admin, err := newChain(remote, "", "test1")
	if err != nil {
		return nil, fmt.Errorf("open node admin signer: %w", err)
	}
	defer admin.Close()
	alice, err := newChain(remote, filepath.Join(state, "keys"), "alice")
	if err != nil {
		return nil, fmt.Errorf("open Alice signer: %w", err)
	}
	defer alice.Close()
	if alice.Address.String() != ids.Alice {
		return nil, errors.New("Alice signer does not match accounts file")
	}
	if err := admin.CheckChain(); err != nil {
		return nil, fmt.Errorf("check E2E chain before setup: %w", err)
	}
	transactions := make([]TxResult, 0, 16)
	staker, err := admin.Deploy("gno.land/r/gnoswap/staker/v1", filepath.Join(root, "tmp", "gnoswap", "contract", "r", "gnoswap", "staker", "v1"))
	if err != nil {
		return nil, fmt.Errorf("deploy protocol-fee staker package: %w", err)
	}
	transactions = append(transactions, staker)
	adapter, err := admin.Deploy(adapterPath, filepath.Join(root, "tests", "e2e", "limit_order", "realm"))
	if err != nil {
		return nil, fmt.Errorf("deploy E2E query and keeper adapter: %w", err)
	}
	transactions = append(transactions, adapter)

	var info Info
	if err := admin.Query("info", &info); err != nil {
		return nil, fmt.Errorf("query E2E setup information: %w", err)
	}
	var page OrderPage
	if err := admin.Query("orders/0/1", &page); err != nil {
		return nil, fmt.Errorf("query initial pending orders: %w", err)
	}
	if len(page.Orders) != 0 {
		return nil, errors.New("E2E setup requires an empty in-memory order book")
	}

	for _, token := range []struct {
		name string
		path string
	}{{"foo", pocTokenFoo}, {"bar", pocTokenBar}} {
		if err := setupCall(&transactions, "fund Alice with "+token.name, admin, token.path, "Transfer", ids.Alice, pocAmount); err != nil {
			return nil, err
		}
		if err := setupCall(&transactions, "fund Bob with "+token.name, admin, token.path, "Transfer", ids.Bob, pocAmount); err != nil {
			return nil, err
		}
	}
	if err := setupCall(&transactions, "approve pool creation fee", admin, pocGNS, "Approve", info.PoolAddress, strconv.FormatInt(info.PoolCreationFee, 10)); err != nil {
		return nil, err
	}
	if err := setupCall(&transactions, "create FOO/BAR pool", admin, pocPool, "CreatePool", info.BarPath, info.FooPath, "500", pocQ96); err != nil {
		return nil, err
	}
	for _, token := range []struct {
		name string
		path string
	}{{"foo", pocTokenFoo}, {"bar", pocTokenBar}} {
		if err := setupCall(&transactions, "approve pool for "+token.name, admin, token.path, "Approve", info.PoolAddress, "100000000"); err != nil {
			return nil, err
		}
	}
	if err := setupCall(&transactions, "mint initial FOO/BAR position", admin, pocPosition, "Mint",
		info.BarPath, info.FooPath, "500", "-10000", "10000", "10000000", "10000000", "0", "0",
		strconv.FormatInt(info.Now+pocLifetime, 10), admin.Address.String(), ""); err != nil {
		return nil, err
	}
	if err := setupCall(&transactions, "approve Alice limit-order escrow", alice, pocTokenFoo, "Approve", info.LimitAddress, pocAmount); err != nil {
		return nil, err
	}
	if info.AdapterAddress == "" {
		return nil, errors.New("query adapter returned no public adapter address")
	}
	adapterAddress := info.AdapterAddress
	if err := setupCall(&transactions, "authorize E2E keeper realm", admin, keeperPath, "GrantRole", "2", adapterAddress); err != nil {
		return nil, err
	}
	if err := saveTransactions(filepath.Join(state, "setup-transactions.json"), transactions); err != nil {
		return nil, err
	}
	return transactions, nil
}

func setupCall(transactions *[]TxResult, operation string, chain *Chain, pkg, function string, args ...string) error {
	tx, err := chain.Call(pkg, function, args...)
	if err != nil {
		return fmt.Errorf("E2E setup %s: %w", operation, err)
	}
	*transactions = append(*transactions, tx)
	return nil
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

func ensurePrivateDir(path string) error {
	if err := os.MkdirAll(path, 0o700); err != nil {
		return err
	}
	return os.Chmod(path, 0o700)
}

func writeAtomicFile(path string, data []byte, mode os.FileMode) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".e2e-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	if err := tmp.Chmod(mode); err != nil {
		_ = tmp.Close()
		return err
	}
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmpName, path)
}

func saveTransactions(path string, transactions []TxResult) error {
	data, err := json.MarshalIndent(transactions, "", "  ")
	if err != nil {
		return fmt.Errorf("encode transaction receipts: %w", err)
	}
	return writeAtomicFile(path, append(data, '\n'), 0o600)
}
