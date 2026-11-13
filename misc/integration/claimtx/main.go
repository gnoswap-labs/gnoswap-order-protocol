package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	_ "github.com/gnolang/gno/gno.land/pkg/sdk/vm"
	"github.com/gnolang/gno/tm2/pkg/amino"
	"github.com/gnolang/gno/tm2/pkg/bft/rpc/client"
	ctypes "github.com/gnolang/gno/tm2/pkg/bft/rpc/core/types"
	rpctypes "github.com/gnolang/gno/tm2/pkg/bft/rpc/lib/types"
	"github.com/gnolang/gno/tm2/pkg/bft/state"
	"github.com/gnolang/gno/tm2/pkg/commands"
	"github.com/gnolang/gno/tm2/pkg/crypto/keys"
	keyclient "github.com/gnolang/gno/tm2/pkg/crypto/keys/client"
	"github.com/gnolang/gno/tm2/pkg/std"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run() error {
	if len(os.Args) != 4 {
		return errors.New("usage: order-claim-tx RPC_ADDR GNOHOME UNSIGNED_TX")
	}

	cli, err := client.NewHTTPClient(os.Args[1])
	if err != nil {
		return err
	}
	defer cli.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()

	data, err := os.ReadFile(os.Args[3])
	if err != nil {
		return err
	}
	var tx std.Tx
	if err := amino.UnmarshalJSON(data, &tx); err != nil {
		return fmt.Errorf("decode unsigned claim: %w", err)
	}

	keybase, err := keys.NewKeyBaseFromDir(os.Args[2])
	if err != nil {
		return err
	}
	info, err := keybase.GetByName("test1")
	if err != nil {
		return err
	}
	account, err := cli.ABCIQuery(ctx, "auth/accounts/"+info.GetAddress().String(), nil)
	if err != nil {
		return err
	}
	if account.Response.Error != nil {
		return fmt.Errorf("query signing account: %v", account.Response.Error)
	}
	var owner struct {
		BaseAccount std.BaseAccount
		Attributes  uint64 `json:"attributes"`
	}
	if err := amino.UnmarshalJSON(account.Response.Data, &owner); err != nil {
		return err
	}
	signBytes, err := tx.GetSignBytes("tendermint_test", owner.BaseAccount.AccountNumber, owner.BaseAccount.Sequence)
	if err != nil {
		return err
	}
	signature, publicKey, err := keybase.Sign("test1", "", signBytes)
	if err != nil {
		return err
	}
	tx.Signatures = []std.Signature{{PubKey: publicKey, Signature: signature}}
	txBytes, err := amino.Marshal(tx)
	if err != nil {
		return err
	}

	// Submit exactly once. CheckTx acceptance is not proof of execution.
	accepted, err := cli.BroadcastTxSync(ctx, txBytes)
	if err != nil {
		return fmt.Errorf("submit claim: %w", err)
	}
	if accepted.Error != nil {
		return fmt.Errorf("claim CheckTx: %v: %s", accepted.Error, accepted.Log)
	}

	pending := state.NoTxResultForHashError{Hash: accepted.Hash}.Error()
	ticks := time.Tick(250 * time.Millisecond)
	for {
		receipt, err := cli.Tx(ctx, accepted.Hash)
		if err == nil {
			if receipt.Height <= 0 || !bytes.Equal(receipt.Tx, txBytes) {
				return errors.New("claim receipt does not identify the committed transaction")
			}
			if receipt.TxResult.IsErr() {
				return fmt.Errorf("claim DeliverTx: %v: %s", receipt.TxResult.Error, receipt.TxResult.Log)
			}
			keyclient.DefaultOnTxSuccess(commands.NewDefaultIO(), tx, &ctypes.ResultBroadcastTxCommit{
				DeliverTx: receipt.TxResult,
				Hash:      receipt.Hash,
				Height:    receipt.Height,
			})
			return nil
		}
		var rpcError *rpctypes.RPCError
		if !errors.As(err, &rpcError) || rpcError.Code != -32603 || rpcError.Data != pending {
			return fmt.Errorf("query claim receipt: %w", err)
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("wait for committed claim: %w", ctx.Err())
		case <-ticks:
		}
	}
}
