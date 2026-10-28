package scenarios

import (
	"context"
	"fmt"
	"strconv"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

// Expired refund: with an empty book, partially fill an expiring order and expect its remainder returned.
func runExpiredRefundScenario(ctx context.Context, h *scenarioHarness) (map[string]any, error) {
	// 1. Read chain time, then create an order that expires shortly after two capped keeper passes.
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	var current chainclient.Info
	if err := h.admin.Query("info", &current); err != nil {
		return nil, err
	}
	if current.MinOrderDuration <= 0 || current.MaxOrderDuration-current.MinOrderDuration < expiryScenarioSlack {
		return nil, fmt.Errorf("configured order duration range %d..%d is too narrow for expiry scenario", current.MinOrderDuration, current.MaxOrderDuration)
	}
	expiresAt := current.Now + current.MinOrderDuration + expiryScenarioSlack
	order, creation, err := h.createOrder(h.alice, orderTerms{
		tokenIn:      h.info.FooPath,
		tokenOut:     h.info.BarPath,
		makingAmount: 1_000_000,
		takingAmount: 700_000,
		slippageBps:  0,
		expiresAt:    expiresAt,
	})
	if err != nil {
		return nil, err
	}

	// 2. Partially fill twice and require the order to retain exactly 400000 input.
	fills := make([]keeperrun.Fill, 0, 2)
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

	// 3. Wait for wall time, then confirm consensus time itself reaches the expiry condition.
	page, err := waitForChainExpiry(ctx, h.admin, expiresAt)
	if err != nil {
		return nil, err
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

	// 4. Claim the expired refund and require both refund event attributes for the remaining input.
	tx, err := h.alice.Call(chainclient.OrderPath, "CancelOrder", strconv.FormatUint(order.ID, 10))
	if err != nil {
		return nil, err
	}
	if err := validReceipt(tx); err != nil {
		return nil, err
	}
	if !tx.HasEvent("LimitOrderExpired",
		chainclient.EventAttribute{Key: "refundIn", Value: "400000"},
		chainclient.EventAttribute{Key: "refundedInput", Value: "400000"},
		chainclient.EventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(partial.ExecutionFee, 10)},
		chainclient.EventAttribute{Key: "userOutput", Value: strconv.FormatInt(partial.GrossOutput-partial.ExecutionFee, 10)}) {
	}
	h.transactions = append(h.transactions, tx)

	// 5. Confirm terminal removal and that the refund leaves prior fill output unchanged.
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

func waitForChainExpiry(ctx context.Context, admin *chainclient.Chain, expiresAt int64) (chainclient.OrderPage, error) {
	waitFor := time.Until(time.Unix(expiresAt+1, 0))
	if waitFor > 0 {
		timer := time.NewTimer(waitFor)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return chainclient.OrderPage{}, ctx.Err()
		case <-timer.C:
		}
	}

	var page chainclient.OrderPage
	// Consensus block time can lag wall time; expiry is an on-chain condition.
	clockDeadline := time.NewTimer(30 * time.Second)
	defer clockDeadline.Stop()
	clockTick := time.NewTicker(500 * time.Millisecond)
	defer clockTick.Stop()
	for {
		if err := admin.Query("orders/0/100", &page); err != nil {
			return chainclient.OrderPage{}, err
		}
		if page.Now >= expiresAt {
			break
		}
		select {
		case <-ctx.Done():
			return chainclient.OrderPage{}, ctx.Err()
		case <-clockDeadline.C:
			return chainclient.OrderPage{}, fmt.Errorf("chain time did not reach expiry: now=%d expiresAt=%d", page.Now, expiresAt)
		case <-clockTick.C:
		}
	}
	return page, nil
}
