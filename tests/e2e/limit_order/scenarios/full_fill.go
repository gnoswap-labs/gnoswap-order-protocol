package scenarios

import (
	"context"
	"fmt"
)

// Full fill: with an empty book, create an executable order and expect one keeper pass to settle it completely.
func runFullFillScenario(_ context.Context, h *scenarioHarness) (map[string]any, error) {
	// 1. Capture balances and create an executable order with its router quote.
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, orderTerms{
		tokenIn:      h.info.FooPath,
		tokenOut:     h.info.BarPath,
		makingAmount: 1_000_000,
		takingAmount: 800_000,
		slippageBps:  0,
		expiresAt:    0,
	})
	if err != nil {
		return nil, err
	}
	quote, userNet, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}

	// 2. Execute once and require the exact full input, user net, and completion receipt.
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

	// 3. Confirm the order is terminal and the owner/escrow balances match the settlement.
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
