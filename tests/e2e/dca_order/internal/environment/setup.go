package environment

import (
	"fmt"
	"path/filepath"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
)

const (
	q96            = "79228162514264337593543950336"
	ownerFunding   = "1000000000"
	ownerAllowance = "1000000000"
	// Liquidity sized so test rounds move the price only slightly.
	liquidityAmount = "10000000"
)

// Setup deploys the query realm, funds the owners, creates the BAR/FOO pool
// with liquidity and the BAZ/FOO pool without any, approves the DCA escrow
// and grants the DCA keeper role to the keeper signer.
func Setup(remote, root, state string) ([]chainclient.TxResult, error) {
	ids, err := ReadAccounts(state)
	if err != nil {
		return nil, err
	}
	admin, err := chainclient.New(remote, "", "test1")
	if err != nil {
		return nil, fmt.Errorf("open node admin signer: %w", err)
	}
	defer admin.Close()
	owners := make([]*chainclient.Chain, 0, 2)
	for _, name := range []string{"alice", "bob"} {
		owner, err := chainclient.New(remote, filepath.Join(state, "keys"), name)
		if err != nil {
			return nil, fmt.Errorf("open %s signer: %w", name, err)
		}
		defer owner.Close()
		if owner.Address.String() != ids.byName(name) {
			return nil, fmt.Errorf("%s signer does not match the accounts file", name)
		}
		owners = append(owners, owner)
	}

	transactions := make([]chainclient.TxResult, 0, 24)
	deployed, err := admin.Deploy(chainclient.QueryPath, filepath.Join(root, "tests", "e2e", "dca_order", "realm"))
	if err != nil {
		return nil, fmt.Errorf("deploy E2E query realm: %w", err)
	}
	transactions = append(transactions, deployed)

	var info chainclient.Info
	if err := admin.MustQuery("info", &info); err != nil {
		return nil, fmt.Errorf("query E2E setup information: %w", err)
	}
	call := func(operation string, signer *chainclient.Chain, pkg, function string, args ...string) error {
		tx, err := signer.Call(pkg, function, args...)
		if err != nil {
			return fmt.Errorf("E2E setup %s: %w", operation, err)
		}
		tx.Operation = operation
		transactions = append(transactions, tx)
		return nil
	}

	tokens := []string{chainclient.FooPath, chainclient.BarPath, chainclient.BazPath}
	for _, owner := range owners {
		for _, token := range tokens {
			if err := call("fund "+owner.Name+" with "+token, admin, token, "Transfer", owner.Address.String(), ownerFunding); err != nil {
				return nil, err
			}
			if err := call(owner.Name+" approves the DCA escrow for "+token, owner, token, "Approve", info.DCAAddress, ownerAllowance); err != nil {
				return nil, err
			}
		}
	}
	if err := call("approve pool creation fees", admin, "gno.land/r/gnoswap/gns", "Approve",
		info.PoolAddress, strconv.FormatInt(2*info.PoolCreationFee, 10)); err != nil {
		return nil, err
	}
	if err := call("create BAR/FOO pool", admin, "gno.land/r/gnoswap/pool", "CreatePool",
		chainclient.BarToken, chainclient.FooToken, chainclient.PoolFee, q96); err != nil {
		return nil, err
	}
	if err := call("create empty BAZ/FOO pool", admin, "gno.land/r/gnoswap/pool", "CreatePool",
		chainclient.BazToken, chainclient.FooToken, chainclient.PoolFee, q96); err != nil {
		return nil, err
	}
	for _, token := range tokens {
		if err := call("approve pool for "+token, admin, token, "Approve", info.PoolAddress, "100000000"); err != nil {
			return nil, err
		}
	}
	mint, err := MintLiquidity(admin, chainclient.BarToken, chainclient.FooToken, info.Now)
	if err != nil {
		return nil, err
	}
	transactions = append(transactions, mint)
	if err := call("grant the DCA keeper role to the keeper", admin, chainclient.KeeperPath, "GrantRole",
		chainclient.DCAKeeperID, ids.Keeper); err != nil {
		return nil, err
	}
	if err := SaveTransactions(filepath.Join(state, "setup-transactions.json"), transactions); err != nil {
		return nil, err
	}
	return transactions, nil
}

// MintLiquidity adds a full-range-enough position around tick 0 to a pool.
// The admin must already have approved the pool for both tokens.
func MintLiquidity(admin *chainclient.Chain, token0, token1 string, now int64) (chainclient.TxResult, error) {
	tx, err := admin.Call("gno.land/r/gnoswap/position", "Mint",
		token0, token1, chainclient.PoolFee, "-10000", "10000", liquidityAmount, liquidityAmount, "0", "0",
		strconv.FormatInt(now+3600, 10), admin.Address.String(), "")
	if err != nil {
		return tx, fmt.Errorf("mint %s/%s liquidity: %w", token0, token1, err)
	}
	tx.Operation = "mint " + token0 + "/" + token1 + " liquidity"
	return tx, nil
}
