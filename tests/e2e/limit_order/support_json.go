package main

import (
	"encoding/json"
	"fmt"
	"os"
)

func saveJSON(path string, value any) error {
	data, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return fmt.Errorf("encode E2E report: %w", err)
	}
	return writeAtomicFile(path, append(data, '\n'), 0o600)
}

func readTransactions(path string) ([]TxResult, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("open transaction receipts %q: %w", path, err)
	}
	defer file.Close()
	var transactions []TxResult
	if err := json.NewDecoder(file).Decode(&transactions); err != nil {
		return nil, fmt.Errorf("decode transaction receipts %q: %w", path, err)
	}
	return transactions, nil
}
