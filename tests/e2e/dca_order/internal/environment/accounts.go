package environment

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"github.com/gnolang/gno/tm2/pkg/crypto/keys"
	keyclient "github.com/gnolang/gno/tm2/pkg/crypto/keys/client"
)

// Accounts are the run's public test addresses. Keeper and Rival are DCA
// keeper signers; their mnemonics stay in the private state directory because
// the external keeper process derives its key from one.
type Accounts struct {
	Alice  string `json:"alice"`
	Bob    string `json:"bob"`
	Keeper string `json:"keeper"`
	Rival  string `json:"rival"`
}

var accountNames = []string{"alice", "bob", "keeper", "rival"}

func (a Accounts) byName(name string) string {
	switch name {
	case "alice":
		return a.Alice
	case "bob":
		return a.Bob
	case "keeper":
		return a.Keeper
	case "rival":
		return a.Rival
	}
	return ""
}

// prepareAccounts creates fresh random keys for one run. Keys are never
// reused across runs: every case starts from a new state directory.
func prepareAccounts(state string) error {
	keyHome := filepath.Join(state, "keys")
	keybase, err := keys.NewKeyBaseFromDir(keyHome)
	if err != nil {
		return fmt.Errorf("open E2E keybase: %w", err)
	}
	defer keybase.CloseDB()

	addresses := make(map[string]string, len(accountNames))
	seen := map[string]bool{}
	for _, name := range accountNames {
		if exists, err := keybase.HasByName(name); err != nil || exists {
			return fmt.Errorf("E2E key %q must not exist in a fresh state directory (err=%v)", name, err)
		}
		mnemonic, err := keyclient.GenerateMnemonic(256)
		if err != nil {
			return fmt.Errorf("generate local E2E key material for %q: %w", name, err)
		}
		info, err := keybase.CreateAccount(name, mnemonic, "", "", 0, 0)
		if err != nil {
			return fmt.Errorf("create local E2E key %q: %w", name, err)
		}
		if name == "keeper" || name == "rival" {
			if err := WriteAtomicFile(MnemonicPath(state, name), []byte(mnemonic+"\n"), 0o600); err != nil {
				return fmt.Errorf("store %s signer mnemonic: %w", name, err)
			}
		}
		address := info.GetAddress().String()
		if seen[address] {
			return errors.New("E2E account keys must be distinct")
		}
		seen[address] = true
		addresses[name] = address
	}
	data, err := json.MarshalIndent(Accounts{
		Alice: addresses["alice"], Bob: addresses["bob"], Keeper: addresses["keeper"], Rival: addresses["rival"],
	}, "", "  ")
	if err != nil {
		return fmt.Errorf("encode public E2E addresses: %w", err)
	}
	return WriteAtomicFile(filepath.Join(state, "accounts.json"), append(data, '\n'), 0o600)
}

// MnemonicPath is the private mnemonic file of a keeper signer.
func MnemonicPath(state, name string) string {
	return filepath.Join(state, "secrets", name+".mnemonic")
}

func ReadAccounts(state string) (Accounts, error) {
	data, err := os.ReadFile(filepath.Join(state, "accounts.json"))
	if err != nil {
		return Accounts{}, fmt.Errorf("read accounts file: %w", err)
	}
	var ids Accounts
	if err := json.Unmarshal(data, &ids); err != nil {
		return Accounts{}, fmt.Errorf("decode accounts file: %w", err)
	}
	for _, name := range accountNames {
		if ids.byName(name) == "" {
			return Accounts{}, fmt.Errorf("accounts file has no %s address", name)
		}
	}
	return ids, nil
}
