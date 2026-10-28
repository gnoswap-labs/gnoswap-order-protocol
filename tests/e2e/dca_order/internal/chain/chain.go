// Package chain is the runner's node client: loopback-only RPC, local
// signing, committed receipts and the E2E query realm's JSON models.
package chain

import (
	"context"
	"encoding/json"
	"fmt"
	"math/big"
	"net"
	"net/url"
	"strings"

	"github.com/gnolang/gno/gno.land/pkg/gnoclient"
	"github.com/gnolang/gno/gno.land/pkg/integration"
	"github.com/gnolang/gno/gno.land/pkg/sdk/vm"
	"github.com/gnolang/gno/gnovm/pkg/gnolang"
	rpcclient "github.com/gnolang/gno/tm2/pkg/bft/rpc/client"
	"github.com/gnolang/gno/tm2/pkg/crypto"
	"github.com/gnolang/gno/tm2/pkg/crypto/keys"
	"github.com/gnolang/gno/tm2/pkg/std"
)

const (
	ChainID     = "dca-order-e2e"
	QueryPath   = "gno.land/r/gnoswap/dca_order_e2e"
	DCAPath     = "gno.land/r/gnoswap/order/dca"
	HaltPath    = "gno.land/r/gnoswap/order/halt"
	KeeperPath  = "gno.land/r/gnoswap/order/keeper"
	FooPath     = "gno.land/r/onbloc/foo"
	BarPath     = "gno.land/r/onbloc/bar"
	BazPath     = "gno.land/r/onbloc/baz"
	FooToken    = FooPath + ".FOO"
	BarToken    = BarPath + ".BAR"
	BazToken    = BazPath + ".BAZ"
	PoolFee     = "500"
	DCAKeeperID = "1"
)

type Info struct {
	DCAAddress          string  `json:"dcaAddress"`
	Implementation      string  `json:"implementation"`
	PoolAddress         string  `json:"poolAddress"`
	RouterAddress       string  `json:"routerAddress"`
	ProtocolFeeAddress  string  `json:"protocolFeeAddress"`
	PoolCreationFee     int64   `json:"poolCreationFee"`
	RouterFeeRate       int64   `json:"routerFeeRate"`
	ExecutionFeeRate    int64   `json:"executionFeeRate"`
	MinExecutionGapRate int64   `json:"minExecutionGapRate"`
	MaxClaimBatchSize   int64   `json:"maxClaimBatchSize"`
	AllowedIntervals    []int64 `json:"allowedIntervals"`
	Now                 int64   `json:"now"`
}

type Balances struct {
	Foo int64 `json:"foo"`
	Bar int64 `json:"bar"`
	Baz int64 `json:"baz"`
}

// Of returns the balance of a token path.
func (b Balances) Of(token string) int64 {
	switch token {
	case FooToken:
		return b.Foo
	case BarToken:
		return b.Bar
	case BazToken:
		return b.Baz
	}
	panic("unknown E2E token " + token)
}

type Order struct {
	ID                 uint64 `json:"id"`
	Owner              string `json:"owner"`
	GroupID            string `json:"groupId"`
	AmountPerExecution int64  `json:"amountPerExecution"`
	ExecutionCount     int64  `json:"executionCount"`
	StartRound         uint64 `json:"startRound"`
	EndRound           uint64 `json:"endRound"`
	DebtX128           string `json:"debtX128"`
	ClaimedAmount      string `json:"claimedAmount"`
	ClaimableAmount    int64  `json:"claimableAmount"`
	ExecutionLogCount  int64  `json:"executionLogCount"`
}

type Group struct {
	ID                             string `json:"id"`
	InputToken                     string `json:"inputToken"`
	OutputToken                    string `json:"outputToken"`
	Interval                       int64  `json:"interval"`
	SlotOffset                     int64  `json:"slotOffset"`
	Round                          uint64 `json:"round"`
	OrderAmount                    int64  `json:"orderAmount"`
	AccumulatedOutputPerAmountX128 string `json:"accumulatedOutputPerAmountX128"`
	NextExecutionTimestamp         int64  `json:"nextExecutionTimestamp"`
	ActiveOrderCount               int64  `json:"activeOrderCount"`
	Now                            int64  `json:"now"`
}

// Accumulator parses the group's X128 accumulator.
func (g Group) Accumulator() (*big.Int, error) {
	value, ok := new(big.Int).SetString(g.AccumulatedOutputPerAmountX128, 10)
	if !ok {
		return nil, fmt.Errorf("group %s has a non-decimal accumulator %q", g.ID, g.AccumulatedOutputPerAmountX128)
	}
	return value, nil
}

type Quote struct {
	GroupID                    string `json:"groupId"`
	SelectedPool               string `json:"selectedPool"`
	AmountIn                   int64  `json:"amountIn,string"`
	ExpectedAmountOut          int64  `json:"expectedAmountOut,string"`
	ExpectedExecutionFeeAmount int64  `json:"expectedExecutionFeeAmount,string"`
	Executable                 bool   `json:"executable"`
}

type Executable struct {
	Groups []string `json:"groups"`
	Now    int64    `json:"now"`
}

type Custody struct {
	Balances              Balances        `json:"balances"`
	PendingExecutionFees  Balances        `json:"pendingExecutionFees"`
	RouterAllowances      Balances        `json:"routerAllowances"`
	ProtocolFeeAllowances Balances        `json:"protocolFeeAllowances"`
	Halt                  map[string]bool `json:"halt"`
	Now                   int64           `json:"now"`
}

type TxResult struct {
	Operation string          `json:"operation"`
	Signer    string          `json:"signer,omitempty"`
	TxHash    string          `json:"txHash"`
	Height    int64           `json:"height"`
	Success   bool            `json:"success"`
	Log       string          `json:"log,omitempty"`
	Events    json.RawMessage `json:"events,omitempty"`
}

type ReceiptEvent struct {
	Type       string           `json:"type"`
	PkgPath    string           `json:"pkg_path"`
	Attributes []EventAttribute `json:"attrs"`
}

type EventAttribute struct {
	Key   string `json:"key"`
	Value string `json:"value"`
}

// EventsOf returns the attributes of every event of a type, in emission order.
func (tx TxResult) EventsOf(eventType string) []map[string]string {
	var events []ReceiptEvent
	if json.Unmarshal(tx.Events, &events) != nil {
		return nil
	}
	var found []map[string]string
	for _, event := range events {
		if event.Type != eventType {
			continue
		}
		attrs := make(map[string]string, len(event.Attributes))
		for _, attr := range event.Attributes {
			attrs[attr.Key] = attr.Value
		}
		found = append(found, attrs)
	}
	return found
}

type Chain struct {
	Client  *gnoclient.Client
	Address crypto.Address
	Name    string
	keybase keys.Keybase
}

// New opens a loopback node client. An empty key opens a read-only client;
// test1 is the public development genesis admin; any other key is read from
// the run's isolated keybase.
func New(remote, home, key string) (*Chain, error) {
	u, err := url.Parse(remote)
	if err != nil {
		return nil, fmt.Errorf("parse local RPC URL: %w", err)
	}
	ip := net.ParseIP(u.Hostname())
	if u.Scheme != "http" || u.User != nil || (u.Hostname() != "localhost" && (ip == nil || !ip.IsLoopback())) {
		return nil, fmt.Errorf("local E2E requires unauthenticated loopback HTTP RPC, got %q", remote)
	}
	rpc, err := rpcclient.NewHTTPClient(remote)
	if err != nil {
		return nil, fmt.Errorf("create RPC client: %w", err)
	}
	chain := &Chain{Client: &gnoclient.Client{RPCClient: rpc}, Name: key}
	if key == "" {
		return chain, nil
	}
	var keybase keys.Keybase
	if home == "" {
		if key != "test1" {
			return nil, fmt.Errorf("signer %q requires an isolated keybase directory", key)
		}
		// The public Gno development genesis identity, never the user's keybase.
		keybase = keys.NewInMemory()
		if _, err := keybase.CreateAccount(key, integration.DefaultAccount_Seed, "", "", 0, 0); err != nil {
			return nil, fmt.Errorf("create development admin signer: %w", err)
		}
	} else {
		keybase, err = keys.NewKeyBaseFromDir(home)
		if err != nil {
			return nil, fmt.Errorf("open keybase: %w", err)
		}
	}
	signer := gnoclient.SignerFromKeybase{Keybase: keybase, Account: key, Password: "", ChainID: ChainID}
	info, err := signer.Info()
	if err != nil {
		keybase.CloseDB()
		return nil, fmt.Errorf("load local signer %q: %w", key, err)
	}
	chain.Client.Signer = signer
	chain.Address = info.GetAddress()
	chain.keybase = keybase
	return chain, nil
}

func (c *Chain) Close() error {
	if c == nil || c.keybase == nil {
		return nil
	}
	c.keybase.CloseDB()
	c.keybase = nil
	return nil
}

func (c *Chain) CheckChain() error {
	status, err := c.Client.RPCClient.Status(context.Background(), nil)
	if err != nil {
		return fmt.Errorf("read node status: %w", err)
	}
	if status.NodeInfo.Network != ChainID {
		return fmt.Errorf("refusing chain %q; E2E requires %q", status.NodeInfo.Network, ChainID)
	}
	return nil
}

// Height returns the latest committed block height.
func (c *Chain) Height() (int64, error) {
	status, err := c.Client.RPCClient.Status(context.Background(), nil)
	if err != nil {
		return 0, fmt.Errorf("read node status: %w", err)
	}
	return status.SyncInfo.LatestBlockHeight, nil
}

// Sequence returns the account's next transaction sequence.
func (c *Chain) Sequence(addr string) (uint64, error) {
	address, err := crypto.AddressFromBech32(addr)
	if err != nil {
		return 0, fmt.Errorf("parse account address %q: %w", addr, err)
	}
	account, _, err := c.Client.QueryAccount(address)
	if err != nil {
		return 0, fmt.Errorf("query account %s: %w", addr, err)
	}
	return account.Sequence, nil
}

func (c *Chain) render(route string) ([]byte, error) {
	body, _, err := c.Client.Render(QueryPath, route)
	if err != nil {
		return nil, fmt.Errorf("query %s: %w", route, err)
	}
	return []byte(body), nil
}

// Query decodes a query realm route. It reports false for a null result
// (a missing order or group) and fails on a realm-reported error.
func (c *Chain) Query(route string, dest any) (bool, error) {
	data, err := c.render(route)
	if err != nil {
		return false, err
	}
	if strings.TrimSpace(string(data)) == "null" {
		return false, nil
	}
	var envelope struct {
		Error string `json:"error"`
	}
	if err := json.Unmarshal(data, &envelope); err != nil {
		return false, fmt.Errorf("decode %s response %q: %w", route, data, err)
	}
	if envelope.Error != "" {
		return false, fmt.Errorf("query %s: %s", route, envelope.Error)
	}
	if err := json.Unmarshal(data, dest); err != nil {
		return false, fmt.Errorf("decode %s: %w", route, err)
	}
	return true, nil
}

// MustQuery is Query for routes that always exist.
func (c *Chain) MustQuery(route string, dest any) error {
	found, err := c.Query(route, dest)
	if err != nil {
		return err
	}
	if !found {
		return fmt.Errorf("query %s returned null", route)
	}
	return nil
}

// Call commits a call and fails unless the transaction succeeded.
func (c *Chain) Call(pkg, function string, args ...string) (TxResult, error) {
	result, err := c.CallReceipt(pkg, function, args...)
	if err != nil {
		return result, err
	}
	if !result.Success {
		return result, fmt.Errorf("%s failed in committed transaction: log=%s", function, result.Log)
	}
	return result, nil
}

// CallReceipt commits a call and returns its receipt, successful or not.
// A transaction rejected before inclusion (CheckTx) is returned as a failed
// receipt with height 0 and its log, so scenarios assert either uniformly.
func (c *Chain) CallReceipt(pkg, function string, args ...string) (TxResult, error) {
	if err := c.CheckChain(); err != nil {
		return TxResult{}, err
	}
	msg := vm.MsgCall{
		Caller:     c.Address,
		PkgPath:    pkg,
		Func:       function,
		Args:       args,
		MaxDeposit: std.NewCoins(std.NewCoin("ugnot", 1_000_000_000)),
	}
	tx, err := gnoclient.NewCallTx(gnoclient.BaseTxCfg{GasFee: "100000000ugnot", GasWanted: 3_000_000_000}, msg)
	if err != nil {
		return TxResult{}, fmt.Errorf("build %s: %w", function, err)
	}
	return c.commitTx(pkg+"."+function, tx)
}

func (c *Chain) Deploy(pkgPath, sourceDir string) (TxResult, error) {
	if err := c.CheckChain(); err != nil {
		return TxResult{}, err
	}
	pkg, err := gnolang.ReadMemPackage(sourceDir, pkgPath, gnolang.MPUserAll)
	if err != nil {
		return TxResult{}, fmt.Errorf("read deployment source %s: %w", pkgPath, err)
	}
	msg := vm.MsgAddPackage{
		Creator:    c.Address,
		Package:    gnolang.MPFProd.FilterMemPackage(pkg),
		MaxDeposit: std.NewCoins(std.NewCoin("ugnot", 1_000_000_000)),
	}
	tx, err := gnoclient.NewAddPackageTx(gnoclient.BaseTxCfg{GasFee: "100000000ugnot", GasWanted: 3_000_000_000}, msg)
	if err != nil {
		return TxResult{}, fmt.Errorf("build deployment %s: %w", pkgPath, err)
	}
	result, err := c.commitTx("deploy "+pkgPath, tx)
	if err != nil {
		return result, err
	}
	if !result.Success {
		return result, fmt.Errorf("deploy %s failed in committed transaction: log=%s", pkgPath, result.Log)
	}
	return result, nil
}

func (c *Chain) commitTx(operation string, tx *std.Tx) (TxResult, error) {
	signed, err := c.Client.SignTx(*tx, 0, 0)
	if err != nil {
		return TxResult{}, fmt.Errorf("sign %s as %s: %w", operation, c.Address, err)
	}
	result, err := c.Client.BroadcastTxCommit(signed)
	if result != nil && result.CheckTx.IsErr() {
		return TxResult{Operation: operation, Signer: c.Address.String(), Log: result.CheckTx.Log}, nil
	}
	if err != nil && (result == nil || result.Height <= 0) {
		return TxResult{}, fmt.Errorf("commit %s: %w", operation, err)
	}
	events, err := json.Marshal(result.DeliverTx.Events)
	if err != nil {
		return TxResult{}, fmt.Errorf("encode %s events: %w", operation, err)
	}
	return TxResult{
		Operation: operation,
		Signer:    c.Address.String(),
		TxHash:    fmt.Sprintf("%X", result.Hash),
		Height:    result.Height,
		Success:   result.DeliverTx.IsOK(),
		Log:       result.DeliverTx.Log,
		Events:    events,
	}, nil
}

// TxEvents fetches a committed transaction's events by hash, for
// transactions sent by another process such as the keeper.
func (c *Chain) TxEvents(hash string) (TxResult, error) {
	raw, err := hexBytes(hash)
	if err != nil {
		return TxResult{}, err
	}
	result, err := c.Client.RPCClient.Tx(context.Background(), raw)
	if err != nil {
		return TxResult{}, fmt.Errorf("fetch tx %s: %w", hash, err)
	}
	events, err := json.Marshal(result.TxResult.Events)
	if err != nil {
		return TxResult{}, fmt.Errorf("encode tx %s events: %w", hash, err)
	}
	return TxResult{
		Operation: "observed " + hash,
		TxHash:    strings.ToUpper(hash),
		Height:    result.Height,
		Success:   result.TxResult.IsOK(),
		Log:       result.TxResult.Log,
		Events:    events,
	}, nil
}

func hexBytes(hash string) ([]byte, error) {
	value, ok := new(big.Int).SetString(hash, 16)
	if !ok || len(hash)%2 != 0 {
		return nil, fmt.Errorf("transaction hash %q is not hex", hash)
	}
	raw := value.Bytes()
	if pad := len(hash)/2 - len(raw); pad > 0 {
		raw = append(make([]byte, pad), raw...)
	}
	return raw, nil
}
