package scenarios

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	rpcclient "github.com/gnolang/gno/tm2/pkg/bft/rpc/client"
	ctypes "github.com/gnolang/gno/tm2/pkg/bft/rpc/core/types"
	"github.com/gnolang/gno/tm2/pkg/bft/types"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"

	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/environment"
)

const (
	keeperRaceInput       = int64(1_000_000)
	keeperRaceHealthyIn   = int64(400_000)
	keeperRaceHealthyOut  = int64(100_000)
	keeperRaceMarketInput = int64(10_000_000)
)

type keeperRaceInterleave func(*scenarioHarness, chainclient.Order, chainclient.Quote, *keeperRaceEvidence) error

// keeperRaceRPC observes real requests and broadcasts; it never supplies fake RPC responses.
type keeperRaceRPC struct {
	rpcclient.Client
	targetOrderID   uint64
	targetQuoteSeen bool
	broadcasts      int
	triggered       bool
	beforeBroadcast func() error
	afterFailure    func(chainclient.TxResult) error
	failedReceipts  []chainclient.TxResult
	hookErr         error
}

func (r *keeperRaceRPC) ABCIQuery(ctx context.Context, path string, data []byte) (*ctypes.ResultABCIQuery, error) {
	if path == "vm/qrender" && strings.HasPrefix(string(data), chainclient.AdapterPath+":quote/"+strconv.FormatUint(r.targetOrderID, 10)+"/") {
		r.targetQuoteSeen = true
	}
	return r.Client.ABCIQuery(ctx, path, data)
}

func (r *keeperRaceRPC) BroadcastTxCommit(ctx context.Context, tx types.Tx) (*ctypes.ResultBroadcastTxCommit, error) {
	if !r.triggered && r.targetQuoteSeen {
		if r.broadcasts != 0 {
			return nil, errors.New("target order was not the first keeper broadcast in the race pass")
		}
		r.triggered = true
		if r.beforeBroadcast != nil {
			if err := r.beforeBroadcast(); err != nil {
				r.hookErr = err
				return nil, err
			}
		}
	}

	result, err := r.Client.BroadcastTxCommit(ctx, tx)
	r.broadcasts++
	if result == nil || result.Height <= 0 || result.CheckTx.IsErr() {
		return result, err
	}
	receipt, receiptErr := keeperRaceReceipt(result)
	if receiptErr != nil {
		r.hookErr = errors.Join(r.hookErr, receiptErr)
		return result, err
	}
	if !receipt.Success {
		r.failedReceipts = append(r.failedReceipts, receipt)
		if r.afterFailure != nil {
			r.hookErr = errors.Join(r.hookErr, r.afterFailure(receipt))
		}
	}
	return result, err
}

func createKeeperRaceOrders(h *scenarioHarness, targetTaking int64) (chainclient.Order, chainclient.Order, error) {
	aliceApproval, err := h.alice.Call(chainclient.BarPath, "Approve", h.info.LimitAddress, strconv.FormatInt(keeperRaceInput, 10))
	if err != nil {
		return chainclient.Order{}, chainclient.Order{}, fmt.Errorf("approve Alice target order input: %w", err)
	}
	h.transactions = append(h.transactions, aliceApproval)
	target, _, err := h.createOrder(h.alice, orderTerms{
		tokenIn:      h.info.BarPath,
		tokenOut:     h.info.FooPath,
		makingAmount: keeperRaceInput,
		takingAmount: targetTaking,
		slippageBps:  0,
		expiresAt:    0,
	})
	if err != nil {
		return chainclient.Order{}, chainclient.Order{}, err
	}
	adminApproval, err := h.admin.Call(chainclient.FooPath, "Approve", h.info.LimitAddress, strconv.FormatInt(keeperRaceHealthyIn, 10))
	if err != nil {
		return chainclient.Order{}, chainclient.Order{}, fmt.Errorf("approve healthy order input: %w", err)
	}
	h.transactions = append(h.transactions, adminApproval)
	healthy, _, err := h.createOrder(h.admin, orderTerms{
		tokenIn:      h.info.FooPath,
		tokenOut:     h.info.BarPath,
		makingAmount: keeperRaceHealthyIn,
		takingAmount: keeperRaceHealthyOut,
		slippageBps:  0,
		expiresAt:    0,
	})
	if err != nil {
		return chainclient.Order{}, chainclient.Order{}, err
	}
	return target, healthy, nil
}

func keeperRaceCancel(h *scenarioHarness, target chainclient.Order, _ chainclient.Quote, evidence *keeperRaceEvidence) error {
	var err error
	evidence.beforeInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	tx, err := h.alice.Call(chainclient.OrderPath, "CancelOrder", strconv.FormatUint(target.ID, 10))
	if err != nil {
		return fmt.Errorf("cancel target after keeper quote: %w", err)
	}
	if !tx.HasEvent("LimitOrderCancelled", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(target.ID, 10)}, chainclient.EventAttribute{Key: "refundIn", Value: strconv.FormatInt(target.MakingAmount, 10)}) {
		return fmt.Errorf("cancel receipt lacks exact input refund: %+v", tx)
	}
	h.transactions = append(h.transactions, tx)
	evidence.interleaveTx = append(evidence.interleaveTx, tx)
	evidence.afterInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	if evidence.afterInterleave.Order != nil || evidence.afterInterleave.Balances["alice"].Bar-evidence.beforeInterleave.Balances["alice"].Bar != target.MakingAmount ||
		evidence.afterInterleave.Balances["alice"].Foo != evidence.beforeInterleave.Balances["alice"].Foo {
		return fmt.Errorf("cancellation did not refund exactly the remaining input without an output payout: before=%+v after=%+v", evidence.beforeInterleave, evidence.afterInterleave)
	}
	return nil
}

func keeperRacePartialFill(h *scenarioHarness, target chainclient.Order, quote chainclient.Quote, evidence *keeperRaceEvidence) error {
	amount := target.MakingAmount / 2
	return keeperRaceCompetingFill(h, target, quote, amount, evidence)
}

func keeperRaceFullFill(h *scenarioHarness, target chainclient.Order, quote chainclient.Quote, evidence *keeperRaceEvidence) error {
	return keeperRaceCompetingFill(h, target, quote, target.MakingAmount, evidence)
}

func keeperRaceCompetingFill(h *scenarioHarness, target chainclient.Order, quote chainclient.Quote, amount int64, evidence *keeperRaceEvidence) error {
	var err error
	evidence.beforeInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	tx, err := h.admin.Call(chainclient.AdapterPath, "ExecuteOrder", strconv.FormatUint(target.ID, 10), strconv.FormatInt(amount, 10), quote.RouteArr, quote.QuoteArr)
	if err != nil {
		return fmt.Errorf("competing keeper fill: %w", err)
	}
	if !tx.HasEvent("LimitOrderFilled", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(target.ID, 10)}, chainclient.EventAttribute{Key: "amountIn", Value: strconv.FormatInt(amount, 10)}) {
		return fmt.Errorf("competing fill receipt does not prove the expected input was consumed: %+v", tx)
	}
	userOutputText, ok := keeperRaceEventValue(tx, "LimitOrderFilled", "userOutput")
	if !ok {
		return fmt.Errorf("competing fill receipt lacks userOutput: %+v", tx)
	}
	userOutput, err := strconv.ParseInt(userOutputText, 10, 64)
	if err != nil {
		return fmt.Errorf("parse competing fill userOutput %q: %w", userOutputText, err)
	}
	h.transactions = append(h.transactions, tx)
	evidence.interleaveTx = append(evidence.interleaveTx, tx)
	evidence.afterInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	if evidence.afterInterleave.Balances["alice"].Foo-evidence.beforeInterleave.Balances["alice"].Foo != userOutput {
		return fmt.Errorf("competing fill paid Alice %d Foo, receipt reports %d: before=%+v after=%+v", evidence.afterInterleave.Balances["alice"].Foo-evidence.beforeInterleave.Balances["alice"].Foo, userOutput, evidence.beforeInterleave.Balances, evidence.afterInterleave.Balances)
	}
	if amount == target.MakingAmount {
		if evidence.afterInterleave.Order != nil {
			return fmt.Errorf("full competing fill left the target order active: %+v", evidence.afterInterleave.Order)
		}
	} else if evidence.afterInterleave.Order == nil || evidence.afterInterleave.Order.FilledInput != amount || evidence.afterInterleave.Order.RemainingInput != target.MakingAmount-amount {
		return fmt.Errorf("partial competing fill left unexpected target principal: %+v", evidence.afterInterleave.Order)
	}
	return nil
}

func keeperRaceMovePrice(h *scenarioHarness, target chainclient.Order, _ chainclient.Quote, evidence *keeperRaceEvidence) error {
	var err error
	evidence.beforeInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	approval, err := h.admin.Call(chainclient.BarPath, "Approve", h.info.RouterAddress, strconv.FormatInt(keeperRaceMarketInput, 10))
	if err != nil {
		return fmt.Errorf("approve independent market trade: %w", err)
	}
	route := h.info.BarPath + ":" + h.info.FooPath + ":500"
	market, err := h.admin.Call("gno.land/r/gnoswap/router", "ExactInSwapRoute",
		h.info.BarPath, h.info.FooPath, strconv.FormatInt(keeperRaceMarketInput, 10), route, "100", "1",
		strconv.FormatInt(time.Now().Unix()+environment.OrderLifetime, 10), "")
	if err != nil {
		return fmt.Errorf("move market after keeper quote: %w", err)
	}
	if !market.HasEvent("ExactInSwap") {
		return fmt.Errorf("market-move receipt lacks ExactInSwap: %+v", market)
	}
	h.transactions = append(h.transactions, approval, market)
	evidence.interleaveTx = append(evidence.interleaveTx, approval, market)

	movedQuote, err := h.admin.QueryQuote(target.ID, target.MakingAmount)
	if err != nil {
		return fmt.Errorf("quote after market move: %w", err)
	}
	minimum, err := keeperrun.MinimumNet(target, target.MakingAmount)
	if err != nil {
		return err
	}
	executionFee, _, err := keeperrun.ExpectedExecutionFee(target, movedQuote.RouterNetOutput)
	if err != nil {
		return err
	}
	if movedQuote.Error != "" || movedQuote.AmountIn != target.MakingAmount || movedQuote.RouterNetOutput-executionFee >= minimum {
		return fmt.Errorf("market move did not make the old fill quote fail the limit: quote=%+v minimumNet=%d executionFee=%d", movedQuote, minimum, executionFee)
	}
	return nil
}

func runKeeperRacePass(
	h *scenarioHarness,
	targetOrderID uint64,
	beforeBroadcast func() error,
	afterFailure func(chainclient.TxResult) error,
) ([]keeperrun.Fill, *keeperRaceRPC, error) {
	originalRPC := h.keeper.Client.RPCClient
	rpc := &keeperRaceRPC{
		Client:          originalRPC,
		targetOrderID:   targetOrderID,
		beforeBroadcast: beforeBroadcast,
		afterFailure:    afterFailure,
	}
	h.keeper.Client.RPCClient = rpc
	fills, err := keeperrun.RunOnce(h.keeper, 0)
	h.keeper.Client.RPCClient = originalRPC
	for _, receipt := range rpc.failedReceipts {
		h.transactions = append(h.transactions, receipt)
	}
	for _, fill := range fills {
		h.transactions = append(h.transactions, fill.Receipt)
	}
	if rpc.hookErr != nil {
		return fills, rpc, errors.Join(err, rpc.hookErr)
	}
	return fills, rpc, err
}

func keeperRaceSnapshotFor(h *scenarioHarness, orderID uint64) (*keeperRaceSnapshot, error) {
	order, err := h.admin.QueryOrder(orderID)
	if err != nil {
		return nil, err
	}
	balances, err := h.balances()
	if err != nil {
		return nil, err
	}
	fooAllowance, err := keeperRaceQueryAllowance(h, "foo", h.info.Escrow, h.info.RouterAddress)
	if err != nil {
		return nil, err
	}
	barAllowance, err := keeperRaceQueryAllowance(h, "bar", h.info.Escrow, h.info.RouterAddress)
	if err != nil {
		return nil, err
	}
	return &keeperRaceSnapshot{Order: order, Balances: balances, FooAllowance: fooAllowance, BarAllowance: barAllowance}, nil
}

func keeperRaceQueryAllowance(h *scenarioHarness, token, owner, spender string) (int64, error) {
	var result struct {
		Allowance int64 `json:"allowance"`
	}
	route := "allowance/" + token + "/" + owner + "/" + spender
	if err := h.admin.Query(route, &result); err != nil {
		return 0, fmt.Errorf("query %s allowance: %w", token, err)
	}
	return result.Allowance, nil
}

func keeperRaceCancelRemainder(h *scenarioHarness, target chainclient.Order) error {
	remaining, err := h.admin.QueryOrder(target.ID)
	if err != nil {
		return err
	}
	if remaining == nil {
		return nil
	}
	refund := remaining.RemainingInput
	tx, err := h.alice.Call(chainclient.OrderPath, "CancelOrder", strconv.FormatUint(target.ID, 10))
	if err != nil {
		return fmt.Errorf("cancel target remainder after race case: %w", err)
	}
	if !tx.HasEvent("LimitOrderCancelled", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(target.ID, 10)}, chainclient.EventAttribute{Key: "refundIn", Value: strconv.FormatInt(refund, 10)}) {
		return fmt.Errorf("race cleanup did not refund exact remaining input: %+v", tx)
	}
	h.transactions = append(h.transactions, tx)
	return nil
}

func keeperRaceEventValue(tx chainclient.TxResult, eventType, key string) (string, bool) {
	var events []chainclient.ReceiptEvent
	if err := json.Unmarshal(tx.Events, &events); err != nil {
		return "", false
	}
	for _, event := range events {
		if event.Type != eventType {
			continue
		}
		for _, attribute := range event.Attributes {
			if attribute.Key == key {
				return attribute.Value, true
			}
		}
	}
	return "", false
}

func keeperRaceReceipt(result *ctypes.ResultBroadcastTxCommit) (chainclient.TxResult, error) {
	events, err := json.Marshal(result.DeliverTx.Events)
	if err != nil {
		return chainclient.TxResult{}, fmt.Errorf("encode committed keeper receipt events: %w", err)
	}
	return chainclient.TxResult{
		TxHash:  fmt.Sprintf("%X", result.Hash),
		Height:  result.Height,
		Success: result.DeliverTx.IsOK(),
		Log:     result.DeliverTx.Log,
		Events:  events,
	}, nil
}
