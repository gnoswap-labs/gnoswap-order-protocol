package scenarios

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"strconv"
	"strings"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

// Minimum net: with an empty book, create an under-minimum order and expect rollback, unchanged state, and full refund.
func runMinimumNetScenario(_ context.Context, h *scenarioHarness) (map[string]any, error) {
	// 1. Capture starting balances and create an order whose Router output is below the keeper minimum.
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
	minimum, err := keeperrun.MinimumNet(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	if quote.RouterNetOutput >= minimum {
		return nil, fmt.Errorf("minimum-net rejection case is executable: quote=%d minimum=%d", quote.RouterNetOutput, minimum)
	}

	// 2. Submit execution and require a committed Router slippage failure with no fill event.
	failed, err := h.alice.CallReceipt(chainclient.AdapterPath, "ExecuteOrder", strconv.FormatUint(order.ID, 10), strconv.FormatInt(order.MakingAmount, 10), quote.RouteArr, quote.QuoteArr)
	if err != nil {
		return nil, err
	}
	if failed.Success || failed.TxHash == "" || failed.Height <= 0 {
		return nil, fmt.Errorf("minimum-net transaction did not produce a failed committed receipt: %+v", failed)
	}
	if !strings.Contains(failed.Log, "[GNOSWAP-ROUTER-001] slippage check failed") {
		return nil, fmt.Errorf("rejected execution did not fail on the Router minimum-output guard: %s", failed.Log)
	}
	if failed.HasEvent("LimitOrderFilled") {
		return nil, fmt.Errorf("rejected minimum-net transaction emitted a fill event: %s", failed.Events)
	}
	h.transactions = append(h.transactions, failed)

	// 3. Verify the failed transaction changed neither pending-order state nor token balances.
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

	// 4. Cancel after rollback and require the complete input refund and terminal order removal.
	refundTx, err := h.alice.Call(chainclient.OrderPath, "CancelOrder", strconv.FormatUint(order.ID, 10))
	if err != nil {
		return nil, fmt.Errorf("order was not refundable after minimum-net rollback: %w", err)
	}
	if err := validReceipt(refundTx); err != nil {
		return nil, err
	}
	if !refundTx.HasEvent("LimitOrderCancelled", chainclient.EventAttribute{Key: "refundIn", Value: "1000000"}) {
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
