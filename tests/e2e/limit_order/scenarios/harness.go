package scenarios

import (
	"errors"
	"fmt"
	"path/filepath"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"

	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/environment"
)

type scenarioHarness struct {
	remote       string
	state        string
	accounts     environment.Accounts
	info         chainclient.Info
	admin        *chainclient.Chain
	alice        *chainclient.Chain
	keeper       *chainclient.Chain
	addresses    map[string]string
	transactions []chainclient.TxResult
	nextOrderID  uint64
}

func newScenarioHarness(remote, state string) (*scenarioHarness, error) {
	accounts, err := environment.ReadAccounts(state)
	if err != nil {
		return nil, err
	}
	setupTransactions, err := readTransactions(filepath.Join(state, "setup-transactions.json"))
	if err != nil {
		return nil, err
	}
	admin, err := chainclient.New(remote, "", "test1")
	if err != nil {
		return nil, fmt.Errorf("open admin signer: %w", err)
	}
	alice, err := chainclient.New(remote, filepath.Join(state, "keys"), "alice")
	if err != nil {
		_ = admin.Close()
		return nil, fmt.Errorf("open Alice signer: %w", err)
	}
	keeper, err := chainclient.New(remote, filepath.Join(state, "keys"), "keeper")
	if err != nil {
		_ = admin.Close()
		_ = alice.Close()
		return nil, fmt.Errorf("open keeper signer: %w", err)
	}
	if admin.Address.IsZero() || alice.Address.String() != accounts.Alice || keeper.Address.String() != accounts.Keeper {
		_ = admin.Close()
		_ = alice.Close()
		_ = keeper.Close()
		return nil, errors.New("local signer addresses do not match isolated E2E accounts")
	}
	for name, chain := range map[string]*chainclient.Chain{"admin": admin, "alice": alice, "keeper": keeper} {
		if err := chain.CheckChain(); err != nil {
			_ = admin.Close()
			_ = alice.Close()
			_ = keeper.Close()
			return nil, fmt.Errorf("check %s signer chain: %w", name, err)
		}
	}
	var info chainclient.Info
	if err := admin.Query("info", &info); err != nil {
		_ = admin.Close()
		_ = alice.Close()
		_ = keeper.Close()
		return nil, fmt.Errorf("query setup information: %w", err)
	}
	orders, err := keeperrun.Orders(admin)
	if err != nil {
		_ = admin.Close()
		_ = alice.Close()
		_ = keeper.Close()
		return nil, err
	}
	if len(orders) != 0 {
		_ = admin.Close()
		_ = alice.Close()
		_ = keeper.Close()
		return nil, fmt.Errorf("scenario requires an empty pending book, found %d orders", len(orders))
	}
	return &scenarioHarness{
		remote: remote, state: state, accounts: accounts, info: info,
		admin: admin, alice: alice, keeper: keeper,
		addresses: map[string]string{
			"alice": accounts.Alice, "bob": accounts.Bob, "admin": admin.Address.String(), "keeper": accounts.Keeper,
			"escrow": info.Escrow, "pool": info.PoolAddress, "router": info.RouterAddress,
		},
		transactions: setupTransactions, nextOrderID: 1,
	}, nil
}

func (h *scenarioHarness) close() {
	_ = h.admin.Close()
	_ = h.alice.Close()
	_ = h.keeper.Close()
}

func openSharedCustodyStory(h *scenarioHarness) (*sharedCustodyStory, error) {
	bob, err := chainclient.New(h.remote, filepath.Join(h.state, "keys"), "bob")
	if err != nil {
		return nil, fmt.Errorf("open Bob signer: %w", err)
	}
	if bob.Address.String() != h.accounts.Bob {
		bob.Close()
		return nil, fmt.Errorf("Bob signer address %s does not match isolated account %s", bob.Address, h.accounts.Bob)
	}
	if err := bob.CheckChain(); err != nil {
		bob.Close()
		return nil, fmt.Errorf("check Bob signer chain: %w", err)
	}
	if h.info.ExecutionFeeRate <= 0 || h.info.ExecutionFeeRate > 1_000 {
		bob.Close()
		return nil, fmt.Errorf("shared custody scenario requires a positive configured execution fee rate, got %d bps", h.info.ExecutionFeeRate)
	}
	return &sharedCustodyStory{h: h, bob: bob}, nil
}
