package chain

import (
	"context"
	"encoding/json"
	"fmt"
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
	ChainID     = "limit-order-e2e"
	AdapterPath = "gno.land/r/gnoswap/limit_order_e2e"
	OrderPath   = "gno.land/r/gnoswap/order/limit"
	KeeperPath  = "gno.land/r/gnoswap/order/keeper"
	FooPath     = "gno.land/r/onbloc/foo"
	BarPath     = "gno.land/r/onbloc/bar"
)

type Order struct {
	ID               uint64 `json:"id"`
	Owner            string `json:"owner"`
	TokenIn          string `json:"tokenIn"`
	TokenOut         string `json:"tokenOut"`
	MakingAmount     int64  `json:"makingAmount"`
	TakingAmount     int64  `json:"takingAmount"`
	SlippageBps      int64  `json:"slippageBps"`
	ExecutionFeeRate int64  `json:"executionFeeRate"`
	CreatedAt        int64  `json:"createdAt"`
	ExpiresAt        int64  `json:"expiresAt"`
	FilledInput      int64  `json:"filledInput"`
	RefundedInput    int64  `json:"refundedInput"`
	RemainingInput   int64  `json:"remainingInput"`
	GrossOutput      int64  `json:"grossOutput"`
	ExecutionFee     int64  `json:"executionFee"`
	Status           string `json:"status"`
}

type OrderPage struct {
	Orders     []Order `json:"orders"`
	NextCursor uint64  `json:"nextCursor"`
	Now        int64   `json:"now"`
}

type Quote struct {
	AmountIn        int64  `json:"amountIn"`
	RouterNetOutput int64  `json:"routerNetOutput"`
	RouteArr        string `json:"routeArr"`
	QuoteArr        string `json:"quoteArr"`
	Error           string `json:"error"`
}

type Balances struct {
	Foo int64 `json:"foo"`
	Bar int64 `json:"bar"`
}

type Info struct {
	FooPath          string `json:"fooPath"`
	BarPath          string `json:"barPath"`
	PoolPath         string `json:"poolPath"`
	LimitAddress     string `json:"limitAddress"`
	Escrow           string `json:"escrow"`
	PoolAddress      string `json:"poolAddress"`
	RouterAddress    string `json:"routerAddress"`
	AdapterAddress   string `json:"adapterAddress"`
	PoolCreationFee  int64  `json:"poolCreationFee"`
	ExecutionFeeRate int64  `json:"executionFeeRate"`
	MinOrderDuration int64  `json:"minOrderDuration"`
	MaxOrderDuration int64  `json:"maxOrderDuration"`
	Now              int64  `json:"now"`
}

type TxResult struct {
	TxHash  string          `json:"txHash"`
	Height  int64           `json:"height"`
	Success bool            `json:"success"`
	Log     string          `json:"log,omitempty"`
	Events  json.RawMessage `json:"events,omitempty"`
}

type ReceiptEvent struct {
	Type       string           `json:"type"`
	Attributes []EventAttribute `json:"attrs"`
}

type EventAttribute struct {
	Key   string `json:"key"`
	Value string `json:"value"`
}

func (tx TxResult) HasEvent(eventType string, expected ...EventAttribute) bool {
	var events []ReceiptEvent
	if json.Unmarshal(tx.Events, &events) != nil {
		return false
	}
	for _, event := range events {
		if event.Type != eventType {
			continue
		}
		matched := true
		for _, wanted := range expected {
			found := false
			for _, actual := range event.Attributes {
				if actual.Key == wanted.Key && actual.Value == wanted.Value {
					found = true
					break
				}
			}
			if !found {
				matched = false
				break
			}
		}
		if matched {
			return true
		}
	}
	return false
}

type Chain struct {
	Client  *gnoclient.Client
	Address crypto.Address
	keybase keys.Keybase
}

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
	chain := &Chain{Client: &gnoclient.Client{RPCClient: rpc}}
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

func (c *Chain) render(route string) ([]byte, error) {
	body, _, err := c.Client.Render(AdapterPath, route)
	if err != nil {
		return nil, fmt.Errorf("query %s: %w", route, err)
	}
	return []byte(body), nil
}

func (c *Chain) Query(route string, dest any) error {
	data, err := c.render(route)
	if err != nil {
		return err
	}
	var envelope struct {
		Error string `json:"error"`
	}
	if err := json.Unmarshal(data, &envelope); err != nil {
		return fmt.Errorf("decode %s response: %w", route, err)
	}
	if envelope.Error != "" {
		return fmt.Errorf("query %s: %s", route, envelope.Error)
	}
	if err := json.Unmarshal(data, dest); err != nil {
		return fmt.Errorf("decode %s: %w", route, err)
	}
	return nil
}

// Router quote rejection is a market outcome, distinct from an RPC failure.
func (c *Chain) QueryQuote(id uint64, amount int64) (Quote, error) {
	route := fmt.Sprintf("quote/%d/%d", id, amount)
	data, err := c.render(route)
	if err != nil {
		return Quote{}, err
	}
	var quote Quote
	if err := json.Unmarshal(data, &quote); err != nil {
		return Quote{}, fmt.Errorf("decode %s: %w", route, err)
	}
	return quote, nil
}

func (c *Chain) QueryOrder(id uint64) (*Order, error) {
	route := fmt.Sprintf("order/%d", id)
	data, err := c.render(route)
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(string(data)) == "null" {
		return nil, nil
	}
	var envelope struct {
		Error string `json:"error"`
	}
	if err := json.Unmarshal(data, &envelope); err != nil {
		return nil, fmt.Errorf("decode %s response: %w", route, err)
	}
	if envelope.Error != "" {
		return nil, fmt.Errorf("query %s: %s", route, envelope.Error)
	}
	var order Order
	if err := json.Unmarshal(data, &order); err != nil {
		return nil, fmt.Errorf("decode %s: %w", route, err)
	}
	return &order, nil
}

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
	return c.commitTx(function, tx)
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
	if err != nil && (result == nil || result.CheckTx.IsErr() || result.Height <= 0) {
		return TxResult{}, fmt.Errorf("commit %s: %w", operation, err)
	}
	events, err := json.Marshal(result.DeliverTx.Events)
	if err != nil {
		return TxResult{}, fmt.Errorf("encode %s events: %w", operation, err)
	}
	return TxResult{
		TxHash:  fmt.Sprintf("%X", result.Hash),
		Height:  result.Height,
		Success: result.DeliverTx.IsOK(),
		Log:     result.DeliverTx.Log,
		Events:  events,
	}, nil
}
