package scenarios

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"strconv"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"

	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/environment"
)

// Conditional book: an initially ineligible order waits untouched, then fills after an independent market swap.
func runConditionalBookScenario(ctx context.Context, h *scenarioHarness) (report map[string]any, runErr error) {
	// 1. Capture balances and create an order that is initially below its keeper minimum.
	before, err := h.balances()
	if err != nil {
		return nil, err
	}
	order, creation, err := h.createOrder(h.alice, orderTerms{
		tokenIn:      h.info.FooPath,
		tokenOut:     h.info.BarPath,
		makingAmount: 1_000_000,
		takingAmount: 1_500_000,
		slippageBps:  0,
		expiresAt:    0,
	})
	if err != nil {
		return nil, err
	}
	initialQuote, _, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	minimum, err := keeperrun.MinimumNet(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	if initialQuote.RouterNetOutput >= minimum {
		return nil, fmt.Errorf("conditional book order was already executable at initial price: quote=%d minimum=%d", initialQuote.RouterNetOutput, minimum)
	}

	// 2. Start the real keeper and confirm an idle pass leaves order and balances unchanged.
	keeper, err := environment.StartKeeper(ctx, h.remote, h.state)
	if err != nil {
		return nil, err
	}
	defer func() { runErr = errors.Join(runErr, keeper.Stop()) }()
	idle, err := keeper.NextPass()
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

	// 3. Move the independent market price and require the real keeper to fill this order.
	const marketInput = int64(10_000_000)
	approval, err := h.admin.Call(chainclient.BarPath, "Approve", h.info.RouterAddress, strconv.FormatInt(marketInput, 10))
	if err != nil {
		return nil, fmt.Errorf("approve independent market trader: %w", err)
	}
	route := h.info.BarPath + ":" + h.info.FooPath + ":500"
	market, err := h.admin.Call("gno.land/r/gnoswap/router", "ExactInSwapRoute",
		h.info.BarPath, h.info.FooPath, strconv.FormatInt(marketInput, 10), route, "100", "1",
		strconv.FormatInt(time.Now().Unix()+environment.OrderLifetime, 10), "")
	if err != nil {
		return nil, fmt.Errorf("move live market price through Router: %w", err)
	}
	if !market.HasEvent("ExactInSwap") {
		return nil, fmt.Errorf("independent market swap receipt lacks swap event: %s", market.Events)
	}
	h.transactions = append(h.transactions, approval, market)
	fills, err := keeper.AwaitFills(order.ID)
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

	// 4. Confirm an idle follow-up pass, terminal removal, and exact owner settlement.
	if err := keeper.AwaitIdle(); err != nil {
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
		"keeperPID": keeper.PID(), "keeperLogPath": keeper.LogPath(), "keeperPassesPath": keeper.PassesPath(),
		"keeperPasses": keeper.Passes(), "fills": fills, "marketApproval": approval,
		"marketSwapReceipt": market, "terminalOrder": terminal, "balancesBefore": before, "balancesAfter": after,
	}, nil
}
