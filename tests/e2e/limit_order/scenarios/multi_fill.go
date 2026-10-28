package scenarios

import (
	"context"
	"fmt"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

// Multi-fill: with an empty book, create an executable order under a 300000-input cap and expect staged completion.
func runMultiFillScenario(_ context.Context, h *scenarioHarness) (map[string]any, error) {
	// 1. Capture the starting balances and create the order whose full input exceeds one keeper pass.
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
	fills := make([]keeperrun.Fill, 0, 4)
	progress := make([]*chainclient.Order, 0, 5)
	progress = append(progress, &order)

	// 2. Run capped keeper passes, retaining each intermediate order state until it completes.
	for range 8 {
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

	// 3. Require terminal completion by multiple ordered receipts with the exact total input.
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

	// 4. Check the cumulative owner settlement and that escrow holds no remaining input.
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
