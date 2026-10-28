package scenarios

import (
	"context"
	"fmt"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

// Partial cancel: with an empty book, partially fill an order then cancel it and expect only its remainder refunded.
func runPartialCancelScenario(_ context.Context, h *scenarioHarness) (map[string]any, error) {
	// 1. Capture starting balances and create an executable order.
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, orderTerms{
		tokenIn:      h.info.FooPath,
		tokenOut:     h.info.BarPath,
		makingAmount: 1_000_000,
		takingAmount: 700_000,
		slippageBps:  0,
		expiresAt:    0,
	})
	if err != nil {
		return nil, err
	}

	// 2. Execute two 300000-input keeper passes and require each partial-fill receipt.
	fills := make([]keeperrun.Fill, 0, 2)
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

	// 3. Confirm the 600000 filled/400000 remaining state before cancellation.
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

	// 4. Cancel as the owner and require the receipt to report a 400000 refund.
	cancel, err := h.alice.Call(chainclient.OrderPath, "CancelOrder", strconv.FormatUint(order.ID, 10))
	if err != nil {
		return nil, err
	}
	if err := validReceipt(cancel); err != nil {
		return nil, err
	}
	if !cancel.HasEvent("LimitOrderCancelled",
		chainclient.EventAttribute{Key: "refundIn", Value: "400000"},
		chainclient.EventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(partial.ExecutionFee, 10)},
		chainclient.EventAttribute{Key: "userOutput", Value: strconv.FormatInt(partial.GrossOutput-partial.ExecutionFee, 10)}) {
		return nil, fmt.Errorf("cancel receipt lacks the expected refund and cumulative execution-fee events: %s", cancel.Events)
	}
	h.transactions = append(h.transactions, cancel)

	// 5. Confirm terminal removal and the exact filled-output, refund, and escrow deltas.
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
