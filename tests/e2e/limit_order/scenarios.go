package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"syscall"
	"time"
)

var scenarioNames = []string{
	"conditional-book",
	"full-fill",
	"multi-fill",
	"partial-cancel",
	"expired-refund",
	"minimum-net",
	"unauthorized",
	"keeper-races",
	"shared-custody",
}

type scenarioHarness struct {
	remote       string
	state        string
	accounts     pocAccounts
	info         Info
	admin        *Chain
	alice        *Chain
	keeper       *Chain
	addresses    map[string]string
	transactions []TxResult
	nextOrderID  uint64
}

func runScenario(ctx context.Context, name, remote, state string) (map[string]any, error) {
	state, err := filepath.Abs(state)
	if err != nil {
		return nil, fmt.Errorf("resolve scenario state: %w", err)
	}
	h, err := newScenarioHarness(remote, state)
	if err != nil {
		return nil, err
	}
	defer h.close()

	var report map[string]any
	switch name {
	case "conditional-book":
		report, err = runConditionalBookScenario(ctx, h)
	case "full-fill":
		report, err = runFullFillScenario(h)
	case "multi-fill":
		report, err = runMultiFillScenario(h)
	case "partial-cancel":
		report, err = runPartialCancelScenario(h)
	case "expired-refund":
		report, err = runExpiredRefundScenario(ctx, h)
	case "minimum-net":
		report, err = runMinimumNetScenario(h)
	case "unauthorized":
		report, err = runUnauthorizedScenario(h)
	case "keeper-races":
		report, err = runKeeperRacesScenario(h)
	case "shared-custody":
		report, err = runSharedCustodyScenario(h)
	default:
		return nil, fmt.Errorf("unknown limit-order scenario %q", name)
	}
	if err != nil {
		_ = saveTransactions(filepath.Join(state, "transactions.json"), h.transactions)
		return nil, fmt.Errorf("scenario %s: %w", name, err)
	}
	report["scenario"] = name
	report["passed"] = true
	report["chainId"] = chainID
	report["accounts"] = map[string]string{"alice": h.accounts.Alice, "bob": h.accounts.Bob, "keeper": h.accounts.Keeper, "admin": h.admin.Address.String()}
	report["transactions"] = h.transactions
	if err := saveJSON(filepath.Join(state, "report.json"), report); err != nil {
		return nil, err
	}
	if err := saveTransactions(filepath.Join(state, "transactions.json"), h.transactions); err != nil {
		return nil, err
	}
	return report, nil
}

func newScenarioHarness(remote, state string) (*scenarioHarness, error) {
	accounts, err := readPOCAccounts(state)
	if err != nil {
		return nil, err
	}
	setupTransactions, err := readTransactions(filepath.Join(state, "setup-transactions.json"))
	if err != nil {
		return nil, err
	}
	admin, err := newChain(remote, "", "test1")
	if err != nil {
		return nil, fmt.Errorf("open admin signer: %w", err)
	}
	alice, err := newChain(remote, filepath.Join(state, "keys"), "alice")
	if err != nil {
		_ = admin.Close()
		return nil, fmt.Errorf("open Alice signer: %w", err)
	}
	keeper, err := newChain(remote, filepath.Join(state, "keys"), "keeper")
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
	for name, chain := range map[string]*Chain{"admin": admin, "alice": alice, "keeper": keeper} {
		if err := chain.CheckChain(); err != nil {
			_ = admin.Close()
			_ = alice.Close()
			_ = keeper.Close()
			return nil, fmt.Errorf("check %s signer chain: %w", name, err)
		}
	}
	var info Info
	if err := admin.Query("info", &info); err != nil {
		_ = admin.Close()
		_ = alice.Close()
		_ = keeper.Close()
		return nil, fmt.Errorf("query setup information: %w", err)
	}
	orders, err := allKeeperOrders(admin)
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

func (h *scenarioHarness) balances() (map[string]Balances, error) {
	balances := make(map[string]Balances, len(h.addresses))
	for name, address := range h.addresses {
		if _, exists := balances[name]; exists {
			continue
		}
		var value Balances
		if err := h.admin.Query("balances/"+address, &value); err != nil {
			return nil, fmt.Errorf("query %s token balances: %w", name, err)
		}
		balances[name] = value
	}
	return balances, nil
}

func (h *scenarioHarness) createOrder(owner *Chain, tokenIn, tokenOut string, making, taking, slippage, expiresAt int64) (Order, TxResult, error) {
	tx, err := owner.Call(orderPath, "CreateOrder", tokenIn, tokenOut,
		strconv.FormatInt(making, 10), strconv.FormatInt(taking, 10),
		strconv.FormatInt(slippage, 10), strconv.FormatInt(expiresAt, 10))
	if err != nil {
		return Order{}, tx, fmt.Errorf("create order: %w", err)
	}
	if err := validReceipt(tx); err != nil {
		return Order{}, tx, err
	}
	if !tx.hasEvent("LimitOrderCreated",
		eventAttribute{Key: "executionFeeRate", Value: strconv.FormatInt(h.info.ExecutionFeeRate, 10)}) {
		return Order{}, tx, errors.New("order creation receipt lacks LimitOrderCreated")
	}
	id := h.nextOrderID
	h.nextOrderID++
	order, err := h.admin.QueryOrder(id)
	if err != nil {
		return Order{}, tx, fmt.Errorf("query created pending order %d: %w", id, err)
	}
	if order == nil || order.ID != id || order.Owner != owner.Address.String() || order.TokenIn != tokenIn || order.TokenOut != tokenOut ||
		order.MakingAmount != making || order.TakingAmount != taking || order.SlippageBps != slippage ||
		order.ExecutionFeeRate != h.info.ExecutionFeeRate || order.Status != "OPEN" || order.RemainingInput != making {
		return Order{}, tx, fmt.Errorf("created order %d does not match the submitted API terms: %+v", id, order)
	}
	h.transactions = append(h.transactions, tx)
	return *order, tx, nil
}

func (h *scenarioHarness) quote(order Order, amount int64) (Quote, int64, error) {
	quote, err := h.admin.QueryQuote(order.ID, amount)
	if err != nil {
		return Quote{}, 0, fmt.Errorf("query order %d router quote: %w", order.ID, err)
	}
	if quote.Error != "" || quote.AmountIn != amount || quote.RouteArr == "" || quote.QuoteArr == "" {
		return quote, 0, fmt.Errorf("invalid executable route quote for order %d: %+v", order.ID, quote)
	}
	executionFee, _, err := keeperExpectedExecutionFee(order, quote.RouterNetOutput)
	if err != nil {
		return Quote{}, 0, err
	}
	if quote.RouterNetOutput < executionFee {
		return Quote{}, 0, fmt.Errorf("quote output %d is below execution fee %d", quote.RouterNetOutput, executionFee)
	}
	return quote, quote.RouterNetOutput - executionFee, nil
}

func (h *scenarioHarness) keeperPass(maxInput uint64) ([]Fill, error) {
	fills, err := runKeeperOnce(h.keeper, maxInput)
	if err != nil {
		return fills, err
	}
	for _, fill := range fills {
		h.transactions = append(h.transactions, fill.Receipt)
	}
	return fills, nil
}

func (h *scenarioHarness) pendingOrders() ([]Order, error) {
	return allKeeperOrders(h.admin)
}

func runFullFillScenario(h *scenarioHarness) (map[string]any, error) {
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, h.info.FooPath, h.info.BarPath, 1_000_000, 800_000, 0, 0)
	if err != nil {
		return nil, err
	}
	quote, userNet, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	fills, err := h.keeperPass(0)
	if err != nil {
		return nil, err
	}
	if len(fills) != 1 || fills[0].SelectedInput != order.MakingAmount || fills[0].ExpectedUserNet != userNet {
		return nil, fmt.Errorf("keeper did not fully execute order %d: %+v", order.ID, fills)
	}
	if err := validFillReceipt(fills[0], true); err != nil {
		return nil, err
	}

	terminal, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	after, err := h.balances()
	if err != nil {
		return nil, err
	}
	pending, err := h.pendingOrders()
	if err != nil {
		return nil, err
	}
	if terminal != nil || len(pending) != 0 {
		return nil, fmt.Errorf("fully filled order remains queryable or pending: order=%+v pending=%+v", terminal, pending)
	}
	if err := requireBalanceDelta("full fill owner input", before["alice"].Foo, after["alice"].Foo, -order.MakingAmount); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("full fill owner output", before["alice"].Bar, after["alice"].Bar, fills[0].ExpectedUserNet); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("full fill escrow input", before["escrow"].Foo, after["escrow"].Foo, 0); err != nil {
		return nil, err
	}
	return map[string]any{
		"createdOrder": order, "creationReceipt": creation, "routerQuote": quote, "fills": fills,
		"terminalOrder": terminal, "pendingOrders": pending, "balancesBefore": before, "balancesAfter": after,
	}, nil
}

func runMultiFillScenario(h *scenarioHarness) (map[string]any, error) {
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, h.info.FooPath, h.info.BarPath, 1_000_000, 700_000, 0, 0)
	if err != nil {
		return nil, err
	}
	fills := make([]Fill, 0, 4)
	progress := make([]*Order, 0, 5)
	progress = append(progress, &order)
	for pass := 0; pass < 8; pass++ {
		step, err := h.keeperPass(300_000)
		if err != nil {
			return nil, err
		}
		if len(step) == 0 {
			return nil, fmt.Errorf("keeper could not complete eligible partial order %d", order.ID)
		}
		fills = append(fills, step...)
		current, err := h.admin.QueryOrder(order.ID)
		if err != nil {
			return nil, err
		}
		if current == nil {
			break
		}
		progress = append(progress, current)
	}
	terminal, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	if terminal != nil || len(fills) < 2 {
		return nil, fmt.Errorf("multi-fill order did not reach terminal completion: fills=%d order=%+v", len(fills), terminal)
	}
	var filled, userOutput int64
	lastHeight := int64(0)
	for index, fill := range fills {
		filled += fill.SelectedInput
		userOutput += fill.ExpectedUserNet
		if fill.Height <= lastHeight || fill.TxHash == "" {
			return nil, fmt.Errorf("invalid fill receipt order: %+v", fill)
		}
		if err := validFillReceipt(fill, index == len(fills)-1); err != nil {
			return nil, err
		}
		lastHeight = fill.Height
	}
	if filled != order.MakingAmount {
		return nil, fmt.Errorf("partial fills consumed %d of %d input", filled, order.MakingAmount)
	}
	after, err := h.balances()
	if err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("multi-fill owner input", before["alice"].Foo, after["alice"].Foo, -order.MakingAmount); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("multi-fill owner output", before["alice"].Bar, after["alice"].Bar, userOutput); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("multi-fill escrow input", before["escrow"].Foo, after["escrow"].Foo, 0); err != nil {
		return nil, err
	}
	return map[string]any{
		"createdOrder": order, "creationReceipt": creation, "fillProgress": progress,
		"fills": fills, "terminalOrder": terminal, "balancesBefore": before, "balancesAfter": after,
	}, nil
}

func runPartialCancelScenario(h *scenarioHarness) (map[string]any, error) {
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, h.info.FooPath, h.info.BarPath, 1_000_000, 700_000, 0, 0)
	if err != nil {
		return nil, err
	}
	fills := make([]Fill, 0, 2)
	for range 2 {
		pass, err := h.keeperPass(300_000)
		if err != nil {
			return nil, err
		}
		if len(pass) != 1 || pass[0].SelectedInput != 300_000 {
			return nil, fmt.Errorf("expected one 300000-input partial fill per pass, got %+v", pass)
		}
		if err := validFillReceipt(pass[0], false); err != nil {
			return nil, err
		}
		fills = append(fills, pass[0])
	}

	partial, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	if partial == nil || partial.FilledInput != 600_000 || partial.RemainingInput != 400_000 || partial.Status != "PARTIALLY_FILLED" {
		return nil, fmt.Errorf("partial order state is inconsistent: %+v", partial)
	}
	beforeCancel, err := h.balances()
	if err != nil {
		return nil, err
	}
	cancel, err := h.alice.Call(orderPath, "CancelOrder", strconv.FormatUint(order.ID, 10))
	if err != nil {
		return nil, err
	}
	if err := validReceipt(cancel); err != nil {
		return nil, err
	}
	if !cancel.hasEvent("LimitOrderCancelled",
		eventAttribute{Key: "refundIn", Value: "400000"},
		eventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(partial.ExecutionFee, 10)},
		eventAttribute{Key: "userOutput", Value: strconv.FormatInt(partial.GrossOutput-partial.ExecutionFee, 10)}) {
		return nil, fmt.Errorf("cancel receipt lacks the expected refund and cumulative execution-fee events: %s", cancel.Events)
	}
	h.transactions = append(h.transactions, cancel)
	terminal, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	after, err := h.balances()
	if err != nil {
		return nil, err
	}
	if terminal != nil {
		return nil, fmt.Errorf("cancelled pending order remains queryable: %+v", terminal)
	}
	if err := requireBalanceDelta("partial cancel owner input", before["alice"].Foo, after["alice"].Foo, -partial.FilledInput); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("partial cancel owner output", before["alice"].Bar, after["alice"].Bar, partial.GrossOutput-partial.ExecutionFee); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("partial cancel refund transfer", beforeCancel["alice"].Foo, after["alice"].Foo, partial.RemainingInput); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("partial cancel escrow", before["escrow"].Foo, after["escrow"].Foo, 0); err != nil {
		return nil, err
	}
	return map[string]any{
		"createdOrder": order, "creationReceipt": creation, "partialOrder": partial, "fills": fills,
		"cancelReceipt": cancel, "refundReturn": partial.RemainingInput, "terminalOrder": terminal,
		"balancesBefore": before, "balancesBeforeCancel": beforeCancel, "balancesAfter": after,
	}, nil
}

func runExpiredRefundScenario(ctx context.Context, h *scenarioHarness) (map[string]any, error) {
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	var current Info
	if err := h.admin.Query("info", &current); err != nil {
		return nil, err
	}
	expiresAt := current.Now + 320
	order, creation, err := h.createOrder(h.alice, h.info.FooPath, h.info.BarPath, 1_000_000, 700_000, 0, expiresAt)
	if err != nil {
		return nil, err
	}
	fills := make([]Fill, 0, 2)
	for range 2 {
		pass, err := h.keeperPass(300_000)
		if err != nil {
			return nil, err
		}
		if len(pass) != 1 || pass[0].SelectedInput != 300_000 {
			return nil, fmt.Errorf("expected one 300000-input partial fill per pass before expiry, got %+v", pass)
		}
		if err := validFillReceipt(pass[0], false); err != nil {
			return nil, err
		}
		fills = append(fills, pass[0])
	}
	partial, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	if partial == nil || partial.FilledInput != 600_000 || partial.RemainingInput != 400_000 || partial.Status != "PARTIALLY_FILLED" {
		return nil, fmt.Errorf("pre-expiry partial order state is inconsistent: %+v", partial)
	}
	waitFor := time.Until(time.Unix(expiresAt+1, 0))
	if waitFor > 0 {
		timer := time.NewTimer(waitFor)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-timer.C:
		}
	}
	var page OrderPage
	// Consensus block time can lag wall time; expiry is an on-chain condition.
	clockDeadline := time.NewTimer(30 * time.Second)
	defer clockDeadline.Stop()
	clockTick := time.NewTicker(500 * time.Millisecond)
	defer clockTick.Stop()
	for {
		if err := h.admin.Query("orders/0/100", &page); err != nil {
			return nil, err
		}
		if page.Now >= expiresAt {
			break
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-clockDeadline.C:
			return nil, fmt.Errorf("chain time did not reach expiry: now=%d expiresAt=%d", page.Now, expiresAt)
		case <-clockTick.C:
		}
	}
	pending, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	if pending == nil || pending.Status != "EXPIRED" || pending.FilledInput != partial.FilledInput || pending.RemainingInput != partial.RemainingInput ||
		page.Now < expiresAt || len(page.Orders) != 1 {
		return nil, fmt.Errorf("partially filled order did not reach its time-derived expired state: order=%+v page=%+v", pending, page)
	}
	beforeRefund, err := h.balances()
	if err != nil {
		return nil, err
	}
	tx, err := h.alice.Call(orderPath, "CancelOrder", strconv.FormatUint(order.ID, 10))
	if err != nil {
		return nil, err
	}
	if err := validReceipt(tx); err != nil {
		return nil, err
	}
	if !tx.hasEvent("LimitOrderExpired",
		eventAttribute{Key: "refundIn", Value: "400000"},
		eventAttribute{Key: "refundedInput", Value: "400000"},
		eventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(partial.ExecutionFee, 10)},
		eventAttribute{Key: "userOutput", Value: strconv.FormatInt(partial.GrossOutput-partial.ExecutionFee, 10)}) {
		return nil, fmt.Errorf("expiry receipt lacks remaining-input refund event: %s", tx.Events)
	}
	h.transactions = append(h.transactions, tx)
	terminal, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	after, err := h.balances()
	if err != nil {
		return nil, err
	}
	if terminal != nil {
		return nil, fmt.Errorf("expired order remains queryable after refund: %+v", terminal)
	}
	if err := requireBalanceDelta("expired refund owner input", before["alice"].Foo, after["alice"].Foo, -partial.FilledInput); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("expired refund owner output", before["alice"].Bar, after["alice"].Bar, partial.GrossOutput-partial.ExecutionFee); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("expired refund escrow", before["escrow"].Foo, after["escrow"].Foo, 0); err != nil {
		return nil, err
	}
	if beforeRefund["alice"].Foo+partial.RemainingInput != after["alice"].Foo || beforeRefund["alice"].Bar != after["alice"].Bar {
		return nil, fmt.Errorf("expiry refund did not return exactly the remaining input without changing prior output: before=%+v after=%+v", beforeRefund["alice"], after["alice"])
	}
	return map[string]any{
		"createdOrder": order, "creationReceipt": creation, "partialOrder": partial, "fills": fills,
		"expiredOrder": pending, "expiredAt": expiresAt, "refundReceipt": tx, "refundReturn": partial.RemainingInput,
		"terminalOrder": terminal, "balancesBefore": before, "balancesBeforeRefund": beforeRefund, "balancesAfter": after,
	}, nil
}

func runMinimumNetScenario(h *scenarioHarness) (map[string]any, error) {
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, h.info.FooPath, h.info.BarPath, 1_000_000, 1_500_000, 0, 0)
	if err != nil {
		return nil, err
	}
	beforeAttempt, err := h.balances()
	if err != nil {
		return nil, err
	}
	beforeOrder, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	quote, _, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	minimum, err := keeperMinimumNet(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	if quote.RouterNetOutput >= minimum {
		return nil, fmt.Errorf("minimum-net rejection case is executable: quote=%d minimum=%d", quote.RouterNetOutput, minimum)
	}
	failed, err := h.alice.CallReceipt(adapterPath, "ExecuteOrder", strconv.FormatUint(order.ID, 10), strconv.FormatInt(order.MakingAmount, 10), quote.RouteArr, quote.QuoteArr)
	if err != nil {
		return nil, err
	}
	if failed.Success || failed.TxHash == "" || failed.Height <= 0 {
		return nil, fmt.Errorf("minimum-net transaction did not produce a failed committed receipt: %+v", failed)
	}
	if !strings.Contains(failed.Log, "[GNOSWAP-ROUTER-001] slippage check failed") {
		return nil, fmt.Errorf("rejected execution did not fail on the Router minimum-output guard: %s", failed.Log)
	}

	if failed.hasEvent("LimitOrderFilled") {
		return nil, fmt.Errorf("rejected minimum-net transaction emitted a fill event: %s", failed.Events)
	}
	h.transactions = append(h.transactions, failed)
	afterAttempt, err := h.balances()
	if err != nil {
		return nil, err
	}
	afterOrder, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	if beforeOrder == nil || afterOrder == nil || *beforeOrder != *afterOrder || !reflect.DeepEqual(beforeAttempt, afterAttempt) {
		return nil, fmt.Errorf("minimum-net rejection mutated pending order or token balances: before=%+v after=%+v beforeBalances=%+v afterBalances=%+v", beforeOrder, afterOrder, beforeAttempt, afterAttempt)
	}
	refundTx, err := h.alice.Call(orderPath, "CancelOrder", strconv.FormatUint(order.ID, 10))
	if err != nil {
		return nil, fmt.Errorf("order was not refundable after minimum-net rollback: %w", err)
	}
	if err := validReceipt(refundTx); err != nil {
		return nil, err
	}
	if !refundTx.hasEvent("LimitOrderCancelled", eventAttribute{Key: "refundIn", Value: "1000000"}) {
		return nil, errors.New("post-rejection cancellation receipt lacks refund event")
	}
	h.transactions = append(h.transactions, refundTx)
	terminal, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	afterRefund, err := h.balances()
	if err != nil {
		return nil, err
	}
	if terminal != nil || afterRefund["alice"].Foo != before["alice"].Foo || afterRefund["escrow"].Foo != before["escrow"].Foo {
		return nil, fmt.Errorf("order did not refund cleanly after rejected fill: order=%+v balances=%+v", terminal, afterRefund)
	}
	return map[string]any{
		"createdOrder": order, "creationReceipt": creation, "routerQuote": quote, "minimumUserOutput": minimum,
		"rejectedExecutionReceipt": failed, "orderBeforeAttempt": beforeOrder, "orderAfterAttempt": afterOrder,
		"balancesBeforeAttempt": beforeAttempt, "balancesAfterAttempt": afterAttempt,
		"refundReceipt": refundTx, "refundReturn": order.MakingAmount, "terminalOrder": terminal,
		"balancesBefore": before, "balancesAfterRefund": afterRefund,
	}, nil
}

func runUnauthorizedScenario(h *scenarioHarness) (map[string]any, error) {
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, h.info.FooPath, h.info.BarPath, 1_000_000, 700_000, 0, 0)
	if err != nil {
		return nil, err
	}
	beforeAttempt, err := h.balances()
	if err != nil {
		return nil, err
	}
	beforeOrder, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	quote, _, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	failed, err := h.alice.CallReceipt(orderPath, "ExecuteOrder", strconv.FormatUint(order.ID, 10), strconv.FormatInt(order.MakingAmount, 10), quote.RouteArr, quote.QuoteArr)
	if err != nil {
		return nil, err
	}
	if failed.Success || failed.TxHash == "" || failed.Height <= 0 {
		return nil, fmt.Errorf("unauthorized execution did not produce a failed committed receipt: %+v", failed)
	}
	if !strings.Contains(failed.Log, "GNOSWAP-ORDER-LIMIT-026") || failed.hasEvent("LimitOrderFilled") {
		return nil, fmt.Errorf("unauthorized receipt lacks the expected access-control rejection: %+v", failed)
	}
	h.transactions = append(h.transactions, failed)
	afterAttempt, err := h.balances()
	if err != nil {
		return nil, err
	}
	afterOrder, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	if beforeOrder == nil || afterOrder == nil || *beforeOrder != *afterOrder || !reflect.DeepEqual(beforeAttempt, afterAttempt) {
		return nil, fmt.Errorf("unauthorized attempt mutated order or token balances: before=%+v after=%+v", beforeOrder, afterOrder)
	}
	fills, err := h.keeperPass(0)
	if err != nil {
		return nil, fmt.Errorf("authorized retry after unauthorized rollback: %w", err)
	}
	if len(fills) != 1 || fills[0].SelectedInput != order.MakingAmount {
		return nil, fmt.Errorf("authorized keeper could not retry order after rollback: %+v", fills)
	}
	if err := validFillReceipt(fills[0], true); err != nil {
		return nil, err
	}

	terminal, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	after, err := h.balances()
	if err != nil {
		return nil, err
	}
	if terminal != nil || after["alice"].Foo != before["alice"].Foo-order.MakingAmount || after["alice"].Bar <= before["alice"].Bar {
		return nil, fmt.Errorf("authorized retry did not settle order: terminal=%+v balances=%+v", terminal, after)
	}
	return map[string]any{
		"createdOrder": order, "creationReceipt": creation, "routerQuote": quote,
		"rejectedExecutionReceipt": failed, "orderBeforeAttempt": beforeOrder, "orderAfterAttempt": afterOrder,
		"balancesBeforeAttempt": beforeAttempt, "balancesAfterAttempt": afterAttempt,
		"authorizedRetryFills": fills, "terminalOrder": terminal, "balancesBefore": before, "balancesAfter": after,
	}, nil
}

func runConditionalBookScenario(ctx context.Context, h *scenarioHarness) (report map[string]any, runErr error) {
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, h.info.FooPath, h.info.BarPath, 1_000_000, 1_500_000, 0, 0)
	if err != nil {
		return nil, err
	}
	initialQuote, _, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	minimum, err := keeperMinimumNet(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	if initialQuote.RouterNetOutput >= minimum {
		return nil, fmt.Errorf("conditional book order was already executable at initial price: quote=%d minimum=%d", initialQuote.RouterNetOutput, minimum)
	}
	keeper, err := startBookKeeper(ctx, h.remote, h.state)
	if err != nil {
		return nil, err
	}
	defer func() { runErr = errors.Join(runErr, keeper.stop()) }()
	idle, err := keeper.nextPass()
	if err != nil {
		return nil, err
	}
	if len(idle) != 0 {
		return nil, fmt.Errorf("live keeper filled a price-waiting order before the market moved: %+v", idle)
	}
	waiting, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	waitingBalances, err := h.balances()
	if err != nil {
		return nil, err
	}
	if waiting == nil || waiting.Status != "OPEN" || waiting.FilledInput != 0 || !reflect.DeepEqual(waitingBalances, mustBalancesAfterCreate(before, h, order)) {
		return nil, fmt.Errorf("price-waiting order changed before market movement: order=%+v balances=%+v", waiting, waitingBalances)
	}
	const marketInput = int64(10_000_000)
	approval, err := h.admin.Call(barPath, "Approve", h.info.RouterAddress, strconv.FormatInt(marketInput, 10))
	if err != nil {
		return nil, fmt.Errorf("approve independent market trader: %w", err)
	}
	route := h.info.BarPath + ":" + h.info.FooPath + ":500"
	market, err := h.admin.Call("gno.land/r/gnoswap/router", "ExactInSwapRoute",
		h.info.BarPath, h.info.FooPath, strconv.FormatInt(marketInput, 10), route, "100", "1",
		strconv.FormatInt(time.Now().Unix()+pocLifetime, 10), "")
	if err != nil {
		return nil, fmt.Errorf("move live market price through Router: %w", err)
	}
	if !market.hasEvent("ExactInSwap") {
		return nil, fmt.Errorf("independent market swap receipt lacks swap event: %s", market.Events)
	}
	h.transactions = append(h.transactions, approval, market)
	fills, err := keeper.awaitFills(order.ID)
	if err != nil {
		return nil, err
	}
	if len(fills) != 1 || fills[0].SelectedInput != order.MakingAmount || !fills[0].Receipt.Success {
		return nil, fmt.Errorf("live keeper did not fill the order after its price condition became executable: %+v", fills)
	}
	if err := validFillReceipt(fills[0], true); err != nil {
		return nil, err
	}

	h.transactions = append(h.transactions, fills[0].Receipt)
	if err := keeper.awaitIdle(); err != nil {
		return nil, err
	}
	terminal, err := h.admin.QueryOrder(order.ID)
	if err != nil {
		return nil, err
	}
	after, err := h.balances()
	if err != nil {
		return nil, err
	}
	if terminal != nil {
		return nil, fmt.Errorf("live keeper full fill left a pending order: %+v", terminal)
	}
	if err := requireBalanceDelta("conditional book owner input", before["alice"].Foo, after["alice"].Foo, -order.MakingAmount); err != nil {
		return nil, err
	}
	if err := requireBalanceDelta("conditional book owner output", before["alice"].Bar, after["alice"].Bar, fills[0].ExpectedUserNet); err != nil {
		return nil, err
	}
	return map[string]any{
		"createdOrder": order, "creationReceipt": creation, "initialQuote": initialQuote,
		"minimumUserOutput": minimum, "waitingOrder": waiting, "waitingBalances": waitingBalances,
		"keeperPID": keeper.cmd.Process.Pid, "keeperLogPath": keeper.logs.Name(), "keeperPassesPath": keeper.output.Name(),
		"keeperPasses": keeper.passes, "fills": fills, "marketApproval": approval,
		"marketSwapReceipt": market, "terminalOrder": terminal, "balancesBefore": before, "balancesAfter": after,
	}, nil
}

func mustBalancesAfterCreate(before map[string]Balances, h *scenarioHarness, order Order) map[string]Balances {
	balances := make(map[string]Balances, len(before))
	for key, value := range before {
		balances[key] = value
	}
	balances["alice"] = Balances{Foo: before["alice"].Foo - order.MakingAmount, Bar: before["alice"].Bar}
	balances["escrow"] = Balances{Foo: before["escrow"].Foo + order.MakingAmount, Bar: before["escrow"].Bar}
	return balances
}

type liveBookKeeper struct {
	cmd     *exec.Cmd
	decoder *json.Decoder
	logs    *os.File
	output  *os.File
	passes  [][]Fill
	stopped bool
}

func startBookKeeper(ctx context.Context, remote, state string) (*liveBookKeeper, error) {
	binary, err := os.Executable()
	if err != nil {
		return nil, err
	}
	logs, err := os.OpenFile(filepath.Join(state, "keeper.log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, err
	}
	output, err := os.OpenFile(filepath.Join(state, "keeper-stdout.log"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, errors.Join(err, logs.Close())
	}
	cmd := exec.CommandContext(ctx, binary, "keeper", "--remote", remote,
		"--home", filepath.Join(state, "keys"), "--key", "keeper", "--interval", "1s")
	cmd.Stderr = logs
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, errors.Join(err, logs.Close(), output.Close())
	}
	if err := cmd.Start(); err != nil {
		return nil, errors.Join(err, logs.Close(), output.Close())
	}
	return &liveBookKeeper{cmd: cmd, decoder: json.NewDecoder(io.TeeReader(stdout, output)), logs: logs, output: output, passes: make([][]Fill, 0)}, nil
}

func (k *liveBookKeeper) nextPass() ([]Fill, error) {
	var fills []Fill
	if err := k.decoder.Decode(&fills); err != nil {
		return nil, fmt.Errorf("live keeper stopped before reporting a pass: %w (see %s)", err, k.logs.Name())
	}
	k.passes = append(k.passes, fills)
	return fills, nil
}

func (k *liveBookKeeper) awaitFills(ids ...uint64) ([]Fill, error) {
	pending := make(map[uint64]bool, len(ids))
	for _, id := range ids {
		pending[id] = true
	}
	all := make([]Fill, 0, len(ids))
	deadline := time.NewTimer(time.Minute)
	defer deadline.Stop()
	for len(pending) != 0 {
		pass := make(chan struct {
			fills []Fill
			err   error
		}, 1)
		go func() {
			fills, err := k.nextPass()
			pass <- struct {
				fills []Fill
				err   error
			}{fills: fills, err: err}
		}()
		select {
		case result := <-pass:
			if result.err != nil {
				return all, result.err
			}
			for _, fill := range result.fills {
				if !pending[fill.OrderID] {
					return all, fmt.Errorf("live keeper filled unexpected order %d while waiting for %v", fill.OrderID, ids)
				}
				delete(pending, fill.OrderID)
				all = append(all, fill)
			}
		case <-deadline.C:
			return all, fmt.Errorf("live keeper did not fill orders %v before timeout", ids)
		}
	}
	return all, nil
}

func (k *liveBookKeeper) awaitIdle() error {
	fills, err := k.nextPass()
	if err != nil {
		return err
	}
	if len(fills) != 0 {
		return fmt.Errorf("live keeper executed orders while an idle pass was required: %+v", fills)
	}
	return nil
}

func (k *liveBookKeeper) stop() error {
	if k.stopped {
		return nil
	}
	k.stopped = true
	var signalErr error
	if k.cmd.ProcessState == nil {
		signalErr = k.cmd.Process.Signal(syscall.SIGTERM)
	}
	waitErr := k.cmd.Wait()
	closeErr := errors.Join(k.logs.Close(), k.output.Close())
	if errors.Is(waitErr, os.ErrProcessDone) || (waitErr != nil && strings.Contains(waitErr.Error(), "signal: terminated")) {
		waitErr = nil
	}
	return errors.Join(signalErr, waitErr, closeErr)
}

func validReceipt(tx TxResult) error {
	if !tx.Success || tx.TxHash == "" || tx.Height <= 0 {
		return fmt.Errorf("expected successful committed transaction receipt, got %+v", tx)
	}
	return nil
}

func validFillReceipt(fill Fill, mustComplete bool) error {
	if err := validReceipt(fill.Receipt); err != nil {
		return fmt.Errorf("fill %d: %w", fill.OrderID, err)
	}
	if !fill.Receipt.hasEvent("LimitOrderFilled",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		eventAttribute{Key: "routeArr", Value: fill.RouteArr},
		eventAttribute{Key: "quoteArr", Value: fill.QuoteArr},
		eventAttribute{Key: "amountIn", Value: strconv.FormatInt(fill.SelectedInput, 10)},
		eventAttribute{Key: "routerNetOutput", Value: strconv.FormatInt(fill.QuotedOut, 10)},
		eventAttribute{Key: "userOutput", Value: strconv.FormatInt(fill.ExpectedUserNet, 10)},
		eventAttribute{Key: "executionFee", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		eventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}) {
		return fmt.Errorf("fill %d receipt does not confirm route, quote, amounts, and snapshotted execution fee: %+v", fill.OrderID, fill.Receipt)
	}
	if fill.ExpectedExecutionFee > 0 && !fill.Receipt.hasEvent("LimitExecutionFeeCollected",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		eventAttribute{Key: "executionFeeAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		eventAttribute{Key: "forwardedAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		eventAttribute{Key: "pendingAmount", Value: "0"}) {
		return fmt.Errorf("fill %d receipt does not confirm execution fee settlement: %+v", fill.OrderID, fill.Receipt)
	}
	if mustComplete && !fill.Receipt.hasEvent("LimitOrderCompleted",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		eventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}) {
		return fmt.Errorf("final fill receipt lacks LimitOrderCompleted with the cumulative execution fee: %+v", fill.Receipt)
	}
	return nil
}

func requireBalanceDelta(label string, before, after, expected int64) error {
	if before > math.MaxInt64-expected && expected > 0 {
		return fmt.Errorf("%s balance delta overflows", label)
	}
	if after-before != expected {
		return fmt.Errorf("%s balance delta is %d, expected %d (before=%d after=%d)", label, after-before, expected, before, after)
	}
	return nil
}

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

func freeLoopbackRPC() (listen, remote string, err error) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", "", err
	}
	listen = listener.Addr().String()
	if err := listener.Close(); err != nil {
		return "", "", err
	}
	return listen, "http://" + listen, nil
}
