package environment

import (
	"errors"
	"fmt"
	"path/filepath"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"
)

func Setup(remote, root, state string) ([]chainclient.TxResult, error) {
	root, state, err := resolvePOCPaths(root, state)
	if err != nil {
		return nil, err
	}
	ids, err := ReadAccounts(state)
	if err != nil {
		return nil, err
	}
	admin, err := chainclient.New(remote, "", "test1")
	if err != nil {
		return nil, fmt.Errorf("open node admin signer: %w", err)
	}
	defer admin.Close()
	alice, err := chainclient.New(remote, filepath.Join(state, "keys"), "alice")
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
	transactions := make([]chainclient.TxResult, 0, 16)
	staker, err := admin.Deploy("gno.land/r/gnoswap/staker/v1", filepath.Join(root, "tmp", "gnoswap", "contract", "r", "gnoswap", "staker", "v1"))
	if err != nil {
		return nil, fmt.Errorf("deploy protocol-fee staker package: %w", err)
	}
	transactions = append(transactions, staker)
	adapter, err := admin.Deploy(chainclient.AdapterPath, filepath.Join(root, "tests", "e2e", "limit_order", "realm"))
	if err != nil {
		return nil, fmt.Errorf("deploy E2E query and keeper adapter: %w", err)
	}
	transactions = append(transactions, adapter)

	var info chainclient.Info
	if err := admin.Query("info", &info); err != nil {
		return nil, fmt.Errorf("query E2E setup information: %w", err)
	}
	var page chainclient.OrderPage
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
		strconv.FormatInt(info.Now+OrderLifetime, 10), admin.Address.String(), ""); err != nil {
		return nil, err
	}
	if err := setupCall(&transactions, "approve Alice limit-order escrow", alice, pocTokenFoo, "Approve", info.LimitAddress, pocAmount); err != nil {
		return nil, err
	}
	if info.AdapterAddress == "" {
		return nil, errors.New("query adapter returned no public adapter address")
	}
	adapterAddress := info.AdapterAddress
	if err := setupCall(&transactions, "authorize E2E keeper realm", admin, chainclient.KeeperPath, "GrantRole", "2", adapterAddress); err != nil {
		return nil, err
	}
	if err := SaveTransactions(filepath.Join(state, "setup-transactions.json"), transactions); err != nil {
		return nil, err
	}
	return transactions, nil
}

func setupCall(transactions *[]chainclient.TxResult, operation string, chain *chainclient.Chain, pkg, function string, args ...string) error {
	tx, err := chain.Call(pkg, function, args...)
	if err != nil {
		return fmt.Errorf("E2E setup %s: %w", operation, err)
	}
	*transactions = append(*transactions, tx)
	return nil
}
