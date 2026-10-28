package scenarios

import (
	"context"
	"fmt"
	"reflect"
	"strconv"
	"strings"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"
)

// Unauthorized: with an empty book, expect owner execution to roll back untouched before keeper completion.
func runUnauthorizedScenario(_ context.Context, h *scenarioHarness) (map[string]any, error) {
	// 1. Capture starting balances and create a keeper-executable order.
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

	// 2. Attempt direct execution as Alice and require the committed access-control rejection.
	failed, err := h.alice.CallReceipt(chainclient.OrderPath, "ExecuteOrder", strconv.FormatUint(order.ID, 10), strconv.FormatInt(order.MakingAmount, 10), quote.RouteArr, quote.QuoteArr)
	if err != nil {
		return nil, err
	}
	if failed.Success || failed.TxHash == "" || failed.Height <= 0 {
		return nil, fmt.Errorf("unauthorized execution did not produce a failed committed receipt: %+v", failed)
	}
	if !strings.Contains(failed.Log, "GNOSWAP-ORDER-LIMIT-026") || failed.HasEvent("LimitOrderFilled") {
		return nil, fmt.Errorf("unauthorized receipt lacks the expected access-control rejection: %+v", failed)
	}
	h.transactions = append(h.transactions, failed)

	// 3. Verify the unauthorized attempt left the order and every tracked balance unchanged.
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

	// 4. Retry through the authorized keeper and require the order to settle completely.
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
