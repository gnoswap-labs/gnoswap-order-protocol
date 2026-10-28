package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/gnolang/gno/tm2/pkg/crypto"
	"github.com/gnolang/gno/tm2/pkg/crypto/keys"
	keyclient "github.com/gnolang/gno/tm2/pkg/crypto/keys/client"
)

type pocAccounts struct {
	Alice  string `json:"alice"`
	Keeper string `json:"keeper"`
	Bob    string `json:"bob"`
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
