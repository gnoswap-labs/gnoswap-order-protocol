package scenarios

import (
	"errors"
	"fmt"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

const (
	defaultOrderLifetime    = int64(3_600)
	orderExpirySafetyMargin = int64(60)
	expiryScenarioSlack     = int64(20)
)

// orderTerms names the on-chain amounts, tolerance and optional expiry for a scenario order.
// An omitted expiry is replaced with a finite deadline derived from current chain time and policy.
type orderTerms struct {
	tokenIn      string
	tokenOut     string
	makingAmount int64
	takingAmount int64
	slippageBps  int64
	expiresAt    int64
}

func (h *scenarioHarness) balances() (map[string]chainclient.Balances, error) {
	balances := make(map[string]chainclient.Balances, len(h.addresses))
	for name, address := range h.addresses {
		if _, exists := balances[name]; exists {
			continue
		}
		var value chainclient.Balances
		if err := h.admin.Query("balances/"+address, &value); err != nil {
			return nil, fmt.Errorf("query %s token balances: %w", name, err)
		}
		balances[name] = value
	}
	return balances, nil
}

func (h *scenarioHarness) createOrder(owner *chainclient.Chain, terms orderTerms) (chainclient.Order, chainclient.TxResult, error) {
	expiresAt := terms.expiresAt
	if expiresAt == 0 {
		var err error
		expiresAt, err = h.futureOrderExpiry()
		if err != nil {
			return chainclient.Order{}, chainclient.TxResult{}, err
		}
	}
	tx, err := owner.Call(chainclient.OrderPath, "CreateOrder", terms.tokenIn, terms.tokenOut,
		strconv.FormatInt(terms.makingAmount, 10), strconv.FormatInt(terms.takingAmount, 10),
		strconv.FormatInt(terms.slippageBps, 10), strconv.FormatInt(expiresAt, 10))
	if err != nil {
		return chainclient.Order{}, tx, fmt.Errorf("create order: %w", err)
	}
	if err := validReceipt(tx); err != nil {
		return chainclient.Order{}, tx, err
	}
	if !tx.HasEvent("LimitOrderCreated",
		chainclient.EventAttribute{Key: "executionFeeRate", Value: strconv.FormatInt(h.info.ExecutionFeeRate, 10)}) {
		return chainclient.Order{}, tx, errors.New("order creation receipt lacks LimitOrderCreated")
	}
	id := h.nextOrderID
	h.nextOrderID++
	order, err := h.admin.QueryOrder(id)
	if err != nil {
		return chainclient.Order{}, tx, fmt.Errorf("query created pending order %d: %w", id, err)
	}
	if order == nil || order.ID != id || order.Owner != owner.Address.String() || order.TokenIn != terms.tokenIn || order.TokenOut != terms.tokenOut ||
		order.MakingAmount != terms.makingAmount || order.TakingAmount != terms.takingAmount || order.SlippageBps != terms.slippageBps || order.ExpiresAt != expiresAt ||
		order.ExecutionFeeRate != h.info.ExecutionFeeRate || order.Status != "OPEN" || order.RemainingInput != terms.makingAmount {
		return chainclient.Order{}, tx, fmt.Errorf("created order %d does not match the submitted API terms: %+v", id, order)
	}
	h.transactions = append(h.transactions, tx)
	return *order, tx, nil
}

func (h *scenarioHarness) futureOrderExpiry() (int64, error) {
	var current chainclient.Info
	if err := h.admin.Query("info", &current); err != nil {
		return 0, fmt.Errorf("query order deadline policy and chain time: %w", err)
	}
	if current.MinOrderDuration <= 0 || current.MaxOrderDuration < current.MinOrderDuration {
		return 0, fmt.Errorf("invalid configured order duration range: min=%d max=%d", current.MinOrderDuration, current.MaxOrderDuration)
	}
	minimumLifetime := current.MinOrderDuration + orderExpirySafetyMargin
	lifetime := min(current.MaxOrderDuration, max(defaultOrderLifetime, minimumLifetime))
	if lifetime < minimumLifetime {
		return 0, fmt.Errorf("configured order duration range %d..%d is too narrow for a safe deadline", current.MinOrderDuration, current.MaxOrderDuration)
	}
	return current.Now + lifetime, nil
}

func (h *scenarioHarness) quote(order chainclient.Order, amount int64) (chainclient.Quote, int64, error) {
	quote, err := h.admin.QueryQuote(order.ID, amount)
	if err != nil {
		return chainclient.Quote{}, 0, fmt.Errorf("query order %d router quote: %w", order.ID, err)
	}
	if quote.Error != "" || quote.AmountIn != amount || quote.RouteArr == "" || quote.QuoteArr == "" {
		return quote, 0, fmt.Errorf("invalid executable route quote for order %d: %+v", order.ID, quote)
	}
	executionFee, _, err := keeperrun.ExpectedExecutionFee(order, quote.RouterNetOutput)
	if err != nil {
		return chainclient.Quote{}, 0, err
	}
	if quote.RouterNetOutput < executionFee {
		return chainclient.Quote{}, 0, fmt.Errorf("quote output %d is below execution fee %d", quote.RouterNetOutput, executionFee)
	}
	return quote, quote.RouterNetOutput - executionFee, nil
}

func (h *scenarioHarness) keeperPass(maxInput uint64) ([]keeperrun.Fill, error) {
	fills, err := keeperrun.RunOnce(h.keeper, maxInput)
	if err != nil {
		return fills, err
	}
	for _, fill := range fills {
		h.transactions = append(h.transactions, fill.Receipt)
	}
	return fills, nil
}

func (h *scenarioHarness) pendingOrders() ([]chainclient.Order, error) {
	return keeperrun.Orders(h.admin)
}

func mustBalancesAfterCreate(before map[string]chainclient.Balances, h *scenarioHarness, order chainclient.Order) map[string]chainclient.Balances {
	balances := make(map[string]chainclient.Balances, len(before))
	for key, value := range before {
		balances[key] = value
	}
	balances["alice"] = chainclient.Balances{Foo: before["alice"].Foo - order.MakingAmount, Bar: before["alice"].Bar}
	balances["escrow"] = chainclient.Balances{Foo: before["escrow"].Foo + order.MakingAmount, Bar: before["escrow"].Bar}
	return balances
}
