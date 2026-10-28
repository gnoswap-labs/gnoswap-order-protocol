package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"reflect"
	"strconv"
	"strings"
	"time"

	rpcclient "github.com/gnolang/gno/tm2/pkg/bft/rpc/client"
	ctypes "github.com/gnolang/gno/tm2/pkg/bft/rpc/core/types"
	"github.com/gnolang/gno/tm2/pkg/bft/types"
)

const (
	keeperRaceInput       = int64(1_000_000)
	keeperRaceHealthyIn   = int64(400_000)
	keeperRaceHealthyOut  = int64(100_000)
	keeperRaceMarketInput = int64(10_000_000)
)

type keeperRaceSnapshot struct {
	Order        *Order              `json:"order"`
	Balances     map[string]Balances `json:"balances"`
	FooAllowance int64               `json:"fooRouterAllowance"`
	BarAllowance int64               `json:"barRouterAllowance"`
}

type keeperRaceRPC struct {
	rpcclient.Client
	targetOrderID   uint64
	targetQuoteSeen bool
	broadcasts      int
	triggered       bool
	beforeBroadcast func() error
	afterFailure    func(TxResult) error
	failedReceipts  []TxResult
	hookErr         error
}

func (r *keeperRaceRPC) ABCIQuery(ctx context.Context, path string, data []byte) (*ctypes.ResultABCIQuery, error) {
	if path == "vm/qrender" && strings.HasPrefix(string(data), adapterPath+":quote/"+strconv.FormatUint(r.targetOrderID, 10)+"/") {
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

func runKeeperRacesScenario(h *scenarioHarness) (map[string]any, error) {
	cases := []struct {
		name         string
		targetTaking int64
		expectedCode string
		interleave   func(*scenarioHarness, Order, Quote, *keeperRaceEvidence) error
	}{
		{
			name:         "cancel-after-quote",
			targetTaking: 200_000,
			expectedCode: "[GNOSWAP-ORDER-LIMIT-010]",
			interleave:   keeperRaceCancel,
		},
		{
			name:         "competing-partial-fill-after-quote",
			targetTaking: 200_000,
			expectedCode: "[GNOSWAP-ORDER-LIMIT-014]",
			interleave:   keeperRacePartialFill,
		},
		{
			name:         "competing-full-fill-after-quote",
			targetTaking: 200_000,
			expectedCode: "[GNOSWAP-ORDER-LIMIT-010]",
			interleave:   keeperRaceFullFill,
		},
		{
			name:         "price-move-after-quote",
			targetTaking: 700_000,
			expectedCode: "[GNOSWAP-ROUTER-001]",
			interleave:   keeperRaceMovePrice,
		},
	}

	caseReports := make([]map[string]any, 0, len(cases))
	for _, testCase := range cases {
		report, err := runKeeperRaceCase(h, testCase.name, testCase.targetTaking, testCase.expectedCode, testCase.interleave)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", testCase.name, err)
		}
		caseReports = append(caseReports, report)
	}

	unexpected, err := runKeeperRaceUnauthorized(h)
	if err != nil {
		return nil, fmt.Errorf("unexpected-error propagation: %w", err)
	}
	return map[string]any{
		"raceCases":           caseReports,
		"unexpectedErrorCase": unexpected,
	}, nil
}

type keeperRaceEvidence struct {
	beforeInterleave *keeperRaceSnapshot
	afterInterleave  *keeperRaceSnapshot
	beforeAttempt    *keeperRaceSnapshot
	afterFailure     *keeperRaceSnapshot
	interleaveTx     []TxResult
	rollbackExact    bool
}

func runKeeperRaceCase(
	h *scenarioHarness,
	name string,
	targetTaking int64,
	expectedCode string,
	interleave func(*scenarioHarness, Order, Quote, *keeperRaceEvidence) error,
) (map[string]any, error) {
	target, healthy, err := createKeeperRaceOrders(h, targetTaking)
	if err != nil {
		return nil, err
	}
	if err := keeperRaceAssertTargetFirst(target, healthy); err != nil {
		return nil, err
	}
	quote, userNet, err := h.quote(target, target.MakingAmount)
	if err != nil {
		return nil, fmt.Errorf("quote target order: %w", err)
	}
	minimum, err := keeperMinimumNet(target, target.MakingAmount)
	if err != nil {
		return nil, err
	}
	if userNet < minimum {
		return nil, fmt.Errorf("target order is not executable before race: net=%d minimum=%d", userNet, minimum)
	}

	evidence := &keeperRaceEvidence{}
	fills, raceRPC, keeperErr := runKeeperRacePass(h, target.ID, func() error {
		if err := interleave(h, target, quote, evidence); err != nil {
			return err
		}
		evidence.afterInterleave, err = keeperRaceSnapshotFor(h, target.ID)
		if err != nil {
			return fmt.Errorf("snapshot state immediately before stale keeper broadcast: %w", err)
		}
		evidence.beforeAttempt = evidence.afterInterleave
		return nil
	}, func(receipt TxResult) error {
		state, err := keeperRaceSnapshotFor(h, target.ID)
		if err != nil {
			return fmt.Errorf("snapshot state immediately after failed keeper broadcast: %w", err)
		}
		evidence.afterFailure = state
		evidence.rollbackExact = reflect.DeepEqual(evidence.beforeAttempt, evidence.afterFailure)
		if !evidence.rollbackExact {
			return fmt.Errorf("failed keeper transaction changed order, balances, or Router allowances: before=%+v after=%+v", evidence.beforeAttempt, evidence.afterFailure)
		}
		if receipt.Success || receipt.TxHash == "" || receipt.Height <= 0 {
			return fmt.Errorf("race failure lacks a committed failed receipt: %+v", receipt)
		}
		return nil
	})
	if keeperErr != nil {
		return nil, fmt.Errorf("run keeper pass: %w", keeperErr)
	}
	if raceRPC.hookErr != nil {
		return nil, fmt.Errorf("race observation: %w", raceRPC.hookErr)
	}
	if !raceRPC.triggered || !raceRPC.targetQuoteSeen {
		return nil, errors.New("keeper did not quote the target before its interleaving broadcast")
	}
	if len(raceRPC.failedReceipts) != 1 {
		return nil, fmt.Errorf("got %d failed committed keeper receipts, want exactly one", len(raceRPC.failedReceipts))
	}
	failed := raceRPC.failedReceipts[0]
	if !strings.Contains(failed.Log, expectedCode) {
		return nil, fmt.Errorf("stale keeper transaction returned log %q, want code %s", failed.Log, expectedCode)
	}
	if !evidence.rollbackExact {
		return nil, errors.New("failed keeper transaction did not preserve exact post-interleave balances and allowances")
	}
	if len(fills) != 1 || fills[0].OrderID != healthy.ID {
		return nil, fmt.Errorf("race did not skip only the changed order and process its healthy peer in the same pass: %+v", fills)
	}
	if err := validFillReceipt(fills[0], true); err != nil {
		return nil, err
	}
	if err := keeperRaceCancelRemainder(h, target); err != nil {
		return nil, err
	}
	pending, err := h.pendingOrders()
	if err != nil {
		return nil, err
	}
	if len(pending) != 0 {
		return nil, fmt.Errorf("race subcase left pending orders: %+v", pending)
	}
	return map[string]any{
		"name":                 name,
		"targetOrder":          target,
		"healthyOrder":         healthy,
		"targetQuote":          quote,
		"expectedRaceCode":     expectedCode,
		"failedKeeperReceipt":  failed,
		"fillsInPass":          fills,
		"interleaveReceipts":   evidence.interleaveTx,
		"beforeInterleave":     evidence.beforeInterleave,
		"afterInterleave":      evidence.afterInterleave,
		"afterFailedBroadcast": evidence.afterFailure,
		"exactRollback":        evidence.rollbackExact,
	}, nil
}

func createKeeperRaceOrders(h *scenarioHarness, targetTaking int64) (Order, Order, error) {
	aliceApproval, err := h.alice.Call(barPath, "Approve", h.info.LimitAddress, strconv.FormatInt(keeperRaceInput, 10))
	if err != nil {
		return Order{}, Order{}, fmt.Errorf("approve Alice target order input: %w", err)
	}
	h.transactions = append(h.transactions, aliceApproval)
	target, _, err := h.createOrder(h.alice, h.info.BarPath, h.info.FooPath, keeperRaceInput, targetTaking, 0, 0)
	if err != nil {
		return Order{}, Order{}, err
	}
	adminApproval, err := h.admin.Call(fooPath, "Approve", h.info.LimitAddress, strconv.FormatInt(keeperRaceHealthyIn, 10))
	if err != nil {
		return Order{}, Order{}, fmt.Errorf("approve healthy order input: %w", err)
	}
	h.transactions = append(h.transactions, adminApproval)
	healthy, _, err := h.createOrder(h.admin, h.info.FooPath, h.info.BarPath, keeperRaceHealthyIn, keeperRaceHealthyOut, 0, 0)
	if err != nil {
		return Order{}, Order{}, err
	}
	return target, healthy, nil
}

func keeperRaceAssertTargetFirst(target, healthy Order) error {
	targetPriority, err := newPriorityOrder(target)
	if err != nil {
		return err
	}
	healthyPriority, err := newPriorityOrder(healthy)
	if err != nil {
		return err
	}
	if comparePriorityOrder(targetPriority, healthyPriority) >= 0 {
		return errors.New("race target must be ordered before the healthy peer")
	}
	return nil
}

func keeperRaceCancel(h *scenarioHarness, target Order, _ Quote, evidence *keeperRaceEvidence) error {
	var err error
	evidence.beforeInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	tx, err := h.alice.Call(orderPath, "CancelOrder", strconv.FormatUint(target.ID, 10))
	if err != nil {
		return fmt.Errorf("cancel target after keeper quote: %w", err)
	}
	if !tx.hasEvent("LimitOrderCancelled", eventAttribute{Key: "orderId", Value: strconv.FormatUint(target.ID, 10)}, eventAttribute{Key: "refundIn", Value: strconv.FormatInt(target.MakingAmount, 10)}) {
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

func keeperRacePartialFill(h *scenarioHarness, target Order, quote Quote, evidence *keeperRaceEvidence) error {
	amount := target.MakingAmount / 2
	return keeperRaceCompetingFill(h, target, quote, amount, evidence)
}

func keeperRaceFullFill(h *scenarioHarness, target Order, quote Quote, evidence *keeperRaceEvidence) error {
	return keeperRaceCompetingFill(h, target, quote, target.MakingAmount, evidence)
}

func keeperRaceCompetingFill(h *scenarioHarness, target Order, quote Quote, amount int64, evidence *keeperRaceEvidence) error {
	var err error
	evidence.beforeInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	tx, err := h.admin.Call(adapterPath, "ExecuteOrder", strconv.FormatUint(target.ID, 10), strconv.FormatInt(amount, 10), quote.RouteArr, quote.QuoteArr)
	if err != nil {
		return fmt.Errorf("competing keeper fill: %w", err)
	}
	if !tx.hasEvent("LimitOrderFilled", eventAttribute{Key: "orderId", Value: strconv.FormatUint(target.ID, 10)}, eventAttribute{Key: "amountIn", Value: strconv.FormatInt(amount, 10)}) {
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

func keeperRaceMovePrice(h *scenarioHarness, target Order, _ Quote, evidence *keeperRaceEvidence) error {
	var err error
	evidence.beforeInterleave, err = keeperRaceSnapshotFor(h, target.ID)
	if err != nil {
		return err
	}
	approval, err := h.admin.Call(barPath, "Approve", h.info.RouterAddress, strconv.FormatInt(keeperRaceMarketInput, 10))
	if err != nil {
		return fmt.Errorf("approve independent market trade: %w", err)
	}
	route := h.info.BarPath + ":" + h.info.FooPath + ":500"
	market, err := h.admin.Call("gno.land/r/gnoswap/router", "ExactInSwapRoute",
		h.info.BarPath, h.info.FooPath, strconv.FormatInt(keeperRaceMarketInput, 10), route, "100", "1",
		strconv.FormatInt(time.Now().Unix()+pocLifetime, 10), "")
	if err != nil {
		return fmt.Errorf("move market after keeper quote: %w", err)
	}
	if !market.hasEvent("ExactInSwap") {
		return fmt.Errorf("market-move receipt lacks ExactInSwap: %+v", market)
	}
	h.transactions = append(h.transactions, approval, market)
	evidence.interleaveTx = append(evidence.interleaveTx, approval, market)

	movedQuote, err := h.admin.QueryQuote(target.ID, target.MakingAmount)
	if err != nil {
		return fmt.Errorf("quote after market move: %w", err)
	}
	minimum, err := keeperMinimumNet(target, target.MakingAmount)
	if err != nil {
		return err
	}
	executionFee, _, err := keeperExpectedExecutionFee(target, movedQuote.RouterNetOutput)
	if err != nil {
		return err
	}
	if movedQuote.Error != "" || movedQuote.AmountIn != target.MakingAmount || movedQuote.RouterNetOutput-executionFee >= minimum {
		return fmt.Errorf("market move did not make the old fill quote fail the limit: quote=%+v minimumNet=%d executionFee=%d", movedQuote, minimum, executionFee)
	}
	return nil
}

func runKeeperRaceUnauthorized(h *scenarioHarness) (map[string]any, error) {
	approval, err := h.alice.Call(barPath, "Approve", h.info.LimitAddress, strconv.FormatInt(keeperRaceInput, 10))
	if err != nil {
		return nil, fmt.Errorf("approve unauthorized-case target input: %w", err)
	}
	h.transactions = append(h.transactions, approval)
	order, _, err := h.createOrder(h.alice, h.info.BarPath, h.info.FooPath, keeperRaceInput, 200_000, 0, 0)
	if err != nil {
		return nil, err
	}
	quote, userNet, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	minimum, err := keeperMinimumNet(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	if userNet < minimum {
		return nil, fmt.Errorf("unauthorized-case order is not executable: net=%d minimum=%d", userNet, minimum)
	}

	var before, after *keeperRaceSnapshot
	fills, raceRPC, keeperErr := runKeeperRacePass(h, order.ID, func() error {
		var err error
		before, err = keeperRaceSnapshotFor(h, order.ID)
		if err != nil {
			return err
		}
		revoked, err := h.admin.Call(keeperPath, "RevokeRole", "2", h.info.AdapterAddress)
		if err != nil {
			return fmt.Errorf("revoke adapter keeper role after quote: %w", err)
		}
		h.transactions = append(h.transactions, revoked)
		return nil
	}, func(receipt TxResult) error {
		var err error
		after, err = keeperRaceSnapshotFor(h, order.ID)
		if err != nil {
			return err
		}
		if !reflect.DeepEqual(before, after) {
			return fmt.Errorf("unauthorized committed failure changed state: before=%+v after=%+v", before, after)
		}
		if receipt.Success || receipt.TxHash == "" || receipt.Height <= 0 {
			return fmt.Errorf("unauthorized attempt lacks committed failed receipt: %+v", receipt)
		}
		return nil
	})
	if keeperErr == nil || !strings.Contains(keeperErr.Error(), "[GNOSWAP-ORDER-LIMIT-026]") {
		return nil, fmt.Errorf("keeper did not propagate the committed unauthorized failure: err=%v fills=%+v", keeperErr, fills)
	}
	if raceRPC.hookErr != nil {
		return nil, fmt.Errorf("observe unauthorized failure rollback: %w", raceRPC.hookErr)
	}
	if !raceRPC.triggered || len(raceRPC.failedReceipts) != 1 || !strings.Contains(raceRPC.failedReceipts[0].Log, "[GNOSWAP-ORDER-LIMIT-026]") {
		return nil, fmt.Errorf("unauthorized attempt lacks a committed access-control failure receipt: %+v", raceRPC.failedReceipts)
	}
	if len(fills) != 0 {
		return nil, fmt.Errorf("keeper returned fills after an unexpected unauthorized error: %+v", fills)
	}

	granted, err := h.admin.Call(keeperPath, "GrantRole", "2", h.info.AdapterAddress)
	if err != nil {
		return nil, fmt.Errorf("restore adapter keeper role: %w", err)
	}
	h.transactions = append(h.transactions, granted)
	if err := keeperRaceCancelRemainder(h, order); err != nil {
		return nil, err
	}
	return map[string]any{
		"order":                 order,
		"quote":                 quote,
		"unexpectedKeeperError": keeperErr.Error(),
		"failedKeeperReceipt":   raceRPC.failedReceipts[0],
		"beforeAttempt":         before,
		"afterFailure":          after,
		"exactRollback":         reflect.DeepEqual(before, after),
	}, nil
}

func runKeeperRacePass(
	h *scenarioHarness,
	targetOrderID uint64,
	beforeBroadcast func() error,
	afterFailure func(TxResult) error,
) ([]Fill, *keeperRaceRPC, error) {
	originalRPC := h.keeper.Client.RPCClient
	rpc := &keeperRaceRPC{
		Client:          originalRPC,
		targetOrderID:   targetOrderID,
		beforeBroadcast: beforeBroadcast,
		afterFailure:    afterFailure,
	}
	h.keeper.Client.RPCClient = rpc
	fills, err := runKeeperOnce(h.keeper, 0)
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

func keeperRaceCancelRemainder(h *scenarioHarness, target Order) error {
	remaining, err := h.admin.QueryOrder(target.ID)
	if err != nil {
		return err
	}
	if remaining == nil {
		return nil
	}
	refund := remaining.RemainingInput
	tx, err := h.alice.Call(orderPath, "CancelOrder", strconv.FormatUint(target.ID, 10))
	if err != nil {
		return fmt.Errorf("cancel target remainder after race case: %w", err)
	}
	if !tx.hasEvent("LimitOrderCancelled", eventAttribute{Key: "orderId", Value: strconv.FormatUint(target.ID, 10)}, eventAttribute{Key: "refundIn", Value: strconv.FormatInt(refund, 10)}) {
		return fmt.Errorf("race cleanup did not refund exact remaining input: %+v", tx)
	}
	h.transactions = append(h.transactions, tx)
	return nil
}

func keeperRaceEventValue(tx TxResult, eventType, key string) (string, bool) {
	var events []receiptEvent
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

func keeperRaceReceipt(result *ctypes.ResultBroadcastTxCommit) (TxResult, error) {
	events, err := json.Marshal(result.DeliverTx.Events)
	if err != nil {
		return TxResult{}, fmt.Errorf("encode committed keeper receipt events: %w", err)
	}
	return TxResult{
		TxHash:  fmt.Sprintf("%X", result.Hash),
		Height:  result.Height,
		Success: result.DeliverTx.IsOK(),
		Log:     result.DeliverTx.Log,
		Events:  events,
	}, nil
}
