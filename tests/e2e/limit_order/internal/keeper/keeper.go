package keeper

import (
	"cmp"
	"fmt"
	"log"
	"math/big"
	"slices"
	"strconv"
	"strings"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"
)

const (
	keeperPageSize             = 100
	keeperMaxCandidateAttempts = 64
	keeperBPS                  = int64(10_000)
)

type Fill struct {
	OrderID                        uint64               `json:"orderId"`
	SelectedInput                  int64                `json:"selectedInput"`
	QuotedOut                      int64                `json:"quotedOut"`
	ExpectedUserNet                int64                `json:"expectedUserNet"`
	ExpectedExecutionFee           int64                `json:"expectedExecutionFee"`
	ExpectedCumulativeExecutionFee int64                `json:"expectedCumulativeExecutionFee"`
	RouteArr                       string               `json:"routeArr"`
	QuoteArr                       string               `json:"quoteArr"`
	TxHash                         string               `json:"txHash"`
	Height                         int64                `json:"height"`
	Receipt                        chainclient.TxResult `json:"receipt"`
}

type priorityOrder struct {
	order      chainclient.Order
	ratioNum   *big.Int
	ratioDenom *big.Int
}

func RunOnce(chain *chainclient.Chain, maxInput uint64) ([]Fill, error) {
	if chain == nil {
		return nil, fmt.Errorf("run keeper: chain is nil")
	}
	orders, err := Orders(chain)
	if err != nil {
		return nil, err
	}
	var info chainclient.Info
	if err := chain.Query("info", &info); err != nil {
		return nil, fmt.Errorf("query chain time: %w", err)
	}
	eligible := make([]priorityOrder, 0, len(orders))
	seen := make(map[uint64]struct{}, len(orders))
	for _, order := range orders {
		if _, exists := seen[order.ID]; exists {
			continue
		}
		seen[order.ID] = struct{}{}
		if order.Status == "EXPIRED" || order.RemainingInput <= 0 || (order.ExpiresAt != 0 && info.Now >= order.ExpiresAt) {
			log.Printf("event=skip orderId=%d reason=not_active status=%s now=%d", order.ID, order.Status, info.Now)
			continue
		}
		priority, err := newPriorityOrder(order)
		if err != nil {
			return nil, fmt.Errorf("prepare order %d priority: %w", order.ID, err)
		}
		eligible = append(eligible, priority)
	}
	slices.SortFunc(eligible, comparePriorityOrder)

	fills := make([]Fill, 0)
	for _, listed := range eligible {
		order, err := chain.QueryOrder(listed.order.ID)
		if err != nil {
			return fills, fmt.Errorf("refresh order %d: %w", listed.order.ID, err)
		}
		if order == nil || order.RemainingInput <= 0 || order.Status == "EXPIRED" {
			continue
		}
		var currentInfo chainclient.Info
		if err := chain.Query("info", &currentInfo); err != nil {
			return fills, fmt.Errorf("refresh chain time for order %d: %w", order.ID, err)
		}
		if order.ExpiresAt != 0 && currentInfo.Now >= order.ExpiresAt {
			log.Printf("event=skip orderId=%d reason=expired now=%d", order.ID, currentInfo.Now)
			continue
		}
		candidate := uint64(order.RemainingInput)
		if maxInput != 0 {
			candidate = min(candidate, maxInput)
		}
		var chosen chainclient.Quote
		var expectedExecutionFee, expectedCumulativeExecutionFee, expectedUserNet int64
		lastRejection := ""
		for attempt := 1; attempt <= keeperMaxCandidateAttempts && candidate > 0; attempt++ {
			quote, err := chain.QueryQuote(order.ID, int64(candidate))
			if err != nil {
				return fills, fmt.Errorf("quote order %d input %d: %w", order.ID, candidate, err)
			}
			minimum, err := MinimumNet(*order, int64(candidate))
			if err != nil {
				return fills, fmt.Errorf("calculate order %d minimum net: %w", order.ID, err)
			}
			executionFee, cumulativeExecutionFee, err := ExpectedExecutionFee(*order, quote.RouterNetOutput)
			if err != nil {
				return fills, fmt.Errorf("calculate order %d execution fee: %w", order.ID, err)
			}
			userNet := quote.RouterNetOutput - executionFee
			reason := "executable"
			switch {
			case quote.Error != "":
				reason = "quote_error"
			case quote.AmountIn != int64(candidate):
				reason = "quote_amount_mismatch"
			case quote.RouterNetOutput <= executionFee || userNet < minimum:
				reason = "minimum_net_not_met"
			}
			log.Printf("event=candidate_quote orderId=%d candidateInput=%d quotedOutput=%d minimumNet=%d executionFee=%d cumulativeExecutionFee=%d reason=%q",
				order.ID, candidate, quote.RouterNetOutput, minimum, executionFee, cumulativeExecutionFee, reason)
			if reason == "executable" {
				chosen, expectedExecutionFee, expectedCumulativeExecutionFee, expectedUserNet = quote, executionFee, cumulativeExecutionFee, userNet
				break
			}
			lastRejection = reason
			candidate /= 2
		}
		if chosen.AmountIn == 0 {
			log.Printf("event=skip orderId=%d reason=no_executable_candidate rejection=%q", order.ID, lastRejection)
			continue
		}
		tx, err := chain.CallReceipt(chainclient.AdapterPath, "ExecuteOrder", strconv.FormatUint(order.ID, 10), strconv.FormatInt(chosen.AmountIn, 10), chosen.RouteArr, chosen.QuoteArr)
		if err != nil {
			return fills, fmt.Errorf("execute order %d input %d: %w", order.ID, chosen.AmountIn, err)
		}
		if !tx.Success {
			expectedRace, reason, stateErr := keeperCommittedRace(chain, order.ID, chosen.AmountIn, tx)
			if stateErr != nil {
				return fills, fmt.Errorf("execute order %d input %d failed committed receipt validation: %w (receipt=%+v)", order.ID, chosen.AmountIn, stateErr, tx)
			}
			if expectedRace {
				log.Printf("event=skip orderId=%d reason=committed_race race=%s txHash=%q height=%d codeLog=%q", order.ID, reason, tx.TxHash, tx.Height, tx.Log)
				continue
			}
			return fills, fmt.Errorf("execute order %d input %d failed in unrecognized committed transaction txHash=%q height=%d log=%q", order.ID, chosen.AmountIn, tx.TxHash, tx.Height, tx.Log)
		}
		if !tx.HasEvent("LimitOrderFilled") {
			return fills, fmt.Errorf("execute order %d receipt lacks LimitOrderFilled event", order.ID)
		}
		fill := Fill{
			OrderID: order.ID, SelectedInput: chosen.AmountIn, QuotedOut: chosen.RouterNetOutput,
			ExpectedUserNet:                expectedUserNet,
			ExpectedExecutionFee:           expectedExecutionFee,
			ExpectedCumulativeExecutionFee: expectedCumulativeExecutionFee,
			RouteArr:                       chosen.RouteArr,
			QuoteArr:                       chosen.QuoteArr, TxHash: tx.TxHash, Height: tx.Height, Receipt: tx,
		}
		fills = append(fills, fill)
		log.Printf("event=fill orderId=%d selectedInput=%d quotedOut=%d userNet=%d executionFee=%d cumulativeExecutionFee=%d txHash=%q height=%d",
			fill.OrderID, fill.SelectedInput, fill.QuotedOut, fill.ExpectedUserNet, fill.ExpectedExecutionFee, fill.ExpectedCumulativeExecutionFee, fill.TxHash, fill.Height)
	}
	return fills, nil
}

func Orders(chain *chainclient.Chain) ([]chainclient.Order, error) {
	orders := make([]chainclient.Order, 0)
	var cursor uint64
	for {
		var page chainclient.OrderPage
		if err := chain.Query(fmt.Sprintf("orders/%d/%d", cursor, keeperPageSize), &page); err != nil {
			return nil, fmt.Errorf("query pending order page at %d: %w", cursor, err)
		}
		orders = append(orders, page.Orders...)
		if page.NextCursor == 0 {
			return orders, nil
		}
		if page.NextCursor <= cursor {
			return nil, fmt.Errorf("pending-order pagination did not advance: %d -> %d", cursor, page.NextCursor)
		}
		cursor = page.NextCursor
	}
}

func newPriorityOrder(order chainclient.Order) (priorityOrder, error) {
	if order.MakingAmount <= 0 || order.TakingAmount <= 0 {
		return priorityOrder{}, fmt.Errorf("order amounts must be positive")
	}
	if order.SlippageBps < 0 || order.SlippageBps > keeperBPS {
		return priorityOrder{}, fmt.Errorf("order slippage %d is outside basis-point range", order.SlippageBps)
	}
	num := new(big.Int).Mul(big.NewInt(order.TakingAmount), big.NewInt(keeperBPS-order.SlippageBps))
	denom := new(big.Int).Mul(big.NewInt(order.MakingAmount), big.NewInt(keeperBPS))
	return priorityOrder{order: order, ratioNum: num, ratioDenom: denom}, nil
}

func comparePriorityOrder(a, b priorityOrder) int {
	if result := cmp.Compare(a.order.TokenIn, b.order.TokenIn); result != 0 {
		return result
	}
	if result := cmp.Compare(a.order.TokenOut, b.order.TokenOut); result != 0 {
		return result
	}
	var left, right big.Int
	left.Mul(a.ratioNum, b.ratioDenom)
	right.Mul(b.ratioNum, a.ratioDenom)
	if result := left.Cmp(&right); result != 0 {
		return result
	}
	if result := cmp.Compare(a.order.CreatedAt, b.order.CreatedAt); result != 0 {
		return result
	}
	return cmp.Compare(a.order.ID, b.order.ID)
}

func ComparePriority(left, right chainclient.Order) (int, error) {
	leftPriority, err := newPriorityOrder(left)
	if err != nil {
		return 0, err
	}
	rightPriority, err := newPriorityOrder(right)
	if err != nil {
		return 0, err
	}
	return comparePriorityOrder(leftPriority, rightPriority), nil
}

func MinimumNet(order chainclient.Order, amountIn int64) (int64, error) {
	if order.MakingAmount <= 0 || order.TakingAmount <= 0 || amountIn <= 0 || order.SlippageBps < 0 || order.SlippageBps > keeperBPS {
		return 0, fmt.Errorf("invalid terms for order %d", order.ID)
	}
	var numerator, denominator, quotient, remainder big.Int
	numerator.Mul(big.NewInt(order.TakingAmount), big.NewInt(amountIn))
	numerator.Mul(&numerator, big.NewInt(keeperBPS-order.SlippageBps))
	denominator.Mul(big.NewInt(order.MakingAmount), big.NewInt(keeperBPS))
	quotient.QuoRem(&numerator, &denominator, &remainder)
	if remainder.Sign() != 0 {
		quotient.Add(&quotient, big.NewInt(1))
	}
	if !quotient.IsInt64() {
		return 0, fmt.Errorf("minimum output for order %d exceeds int64", order.ID)
	}
	return quotient.Int64(), nil
}

func ExpectedExecutionFee(order chainclient.Order, routerOutput int64) (int64, int64, error) {
	if routerOutput < 0 || order.ExecutionFeeRate < 0 || order.ExecutionFeeRate > 1_000 {
		return 0, 0, fmt.Errorf("invalid execution fee terms for order %d", order.ID)
	}
	var cumulativeGross, cumulativeExecutionFee, executionFee big.Int
	cumulativeGross.Add(big.NewInt(order.GrossOutput), big.NewInt(routerOutput))
	cumulativeExecutionFee.Mul(&cumulativeGross, big.NewInt(order.ExecutionFeeRate))
	cumulativeExecutionFee.Quo(&cumulativeExecutionFee, big.NewInt(keeperBPS))
	executionFee.Sub(&cumulativeExecutionFee, big.NewInt(order.ExecutionFee))
	if !cumulativeExecutionFee.IsInt64() || cumulativeExecutionFee.Sign() < 0 ||
		!executionFee.IsInt64() || executionFee.Sign() < 0 {
		return 0, 0, fmt.Errorf("invalid cumulative execution fee for order %d", order.ID)
	}
	return executionFee.Int64(), cumulativeExecutionFee.Int64(), nil
}

const (
	keeperCodeOrderNotFound  = "[GNOSWAP-ORDER-LIMIT-010]"
	keeperCodeOrderNotActive = "[GNOSWAP-ORDER-LIMIT-011]"
	keeperCodeOrderExpired   = "[GNOSWAP-ORDER-LIMIT-012]"
	keeperCodeInvalidFill    = "[GNOSWAP-ORDER-LIMIT-014]"
	keeperCodeLimitSlippage  = "[GNOSWAP-ORDER-LIMIT-016]"
	keeperCodeRouterSlippage = "[GNOSWAP-ROUTER-001]"
)

func keeperOrderIsPending(order *chainclient.Order) bool {
	return order != nil && order.RemainingInput > 0 &&
		(order.Status == "OPEN" || order.Status == "PARTIALLY_FILLED")
}

func keeperCommittedRace(chain *chainclient.Chain, orderID uint64, attemptedInput int64, tx chainclient.TxResult) (bool, string, error) {
	if tx.Success || tx.TxHash == "" || tx.Height <= 0 {
		return false, "", fmt.Errorf("receipt lacks committed failed-transaction evidence")
	}

	switch {
	case keeperReceiptHasCode(tx, keeperCodeOrderNotFound):
		order, err := chain.QueryOrder(orderID)
		if err != nil {
			return false, "", fmt.Errorf("refresh missing order %d: %w", orderID, err)
		}
		if order == nil {
			return true, "order_gone", nil
		}
		return false, "", fmt.Errorf("receipt reports missing order %d but it remains present with status %s and remaining input %d", orderID, order.Status, order.RemainingInput)

	case keeperReceiptHasCode(tx, keeperCodeOrderNotActive):
		order, err := chain.QueryOrder(orderID)
		if err != nil {
			return false, "", fmt.Errorf("refresh inactive order %d: %w", orderID, err)
		}
		if !keeperOrderIsPending(order) {
			return true, "order_inactive", nil
		}
		return false, "", fmt.Errorf("receipt reports inactive order %d but it remains active with remaining input %d", orderID, order.RemainingInput)

	case keeperReceiptHasCode(tx, keeperCodeOrderExpired):
		order, err := chain.QueryOrder(orderID)
		if err != nil {
			return false, "", fmt.Errorf("refresh expired order %d: %w", orderID, err)
		}
		if order == nil || order.Status == "EXPIRED" {
			return true, "order_expired", nil
		}
		var info chainclient.Info
		if err := chain.Query("info", &info); err != nil {
			return false, "", fmt.Errorf("refresh time for expired order %d: %w", orderID, err)
		}
		if order.ExpiresAt != 0 && info.Now >= order.ExpiresAt {
			return true, "order_expired", nil
		}
		return false, "", fmt.Errorf("receipt reports expired order %d but it remains active at chain time %d", orderID, info.Now)

	case keeperReceiptHasCode(tx, keeperCodeInvalidFill):
		order, err := chain.QueryOrder(orderID)
		if err != nil {
			return false, "", fmt.Errorf("refresh fill quantity for order %d: %w", orderID, err)
		}
		if attemptedInput > 0 && keeperOrderIsPending(order) && order.RemainingInput < attemptedInput {
			return true, "stale_fill_quantity", nil
		}
		return false, "", fmt.Errorf("receipt reports invalid fill quantity for order %d, but refreshed remaining input does not prove a competing partial fill (attempted=%d order=%+v)", orderID, attemptedInput, order)

	case keeperReceiptHasCode(tx, keeperCodeLimitSlippage) || keeperReceiptHasCode(tx, keeperCodeRouterSlippage):
		order, err := chain.QueryOrder(orderID)
		if err != nil {
			return false, "", fmt.Errorf("refresh slippage-rejected order %d: %w", orderID, err)
		}
		if !keeperOrderIsPending(order) || order.RemainingInput < attemptedInput || attemptedInput <= 0 {
			return false, "", fmt.Errorf("receipt reports slippage for order %d but refreshed order state does not match the attempted fill (attempted=%d order=%+v)", orderID, attemptedInput, order)
		}
		var info chainclient.Info
		if err := chain.Query("info", &info); err != nil {
			return false, "", fmt.Errorf("refresh time for slippage-rejected order %d: %w", orderID, err)
		}
		if order.ExpiresAt != 0 && info.Now >= order.ExpiresAt {
			return false, "", fmt.Errorf("receipt reports slippage for order %d but refreshed chain time %d shows it expired", orderID, info.Now)
		}
		quote, err := chain.QueryQuote(orderID, attemptedInput)
		if err != nil {
			return false, "", fmt.Errorf("refresh quote for slippage-rejected order %d: %w", orderID, err)
		}
		if quote.Error != "" || quote.AmountIn != attemptedInput {
			return false, "", fmt.Errorf("receipt reports slippage for order %d but refreshed quote is not an exact-input market quote: %+v", orderID, quote)
		}
		minimum, err := MinimumNet(*order, attemptedInput)
		if err != nil {
			return false, "", fmt.Errorf("recalculate minimum output for order %d: %w", orderID, err)
		}
		executionFee, _, err := ExpectedExecutionFee(*order, quote.RouterNetOutput)
		if err != nil {
			return false, "", fmt.Errorf("recalculate execution fee for order %d: %w", orderID, err)
		}
		if quote.RouterNetOutput-executionFee < minimum {
			return true, "market_slippage", nil
		}
		return false, "", fmt.Errorf("receipt reports slippage for order %d but refreshed user net %d still meets minimum %d", orderID, quote.RouterNetOutput-executionFee, minimum)
	}
	return false, "", nil
}

func keeperReceiptHasCode(tx chainclient.TxResult, code string) bool {
	return !tx.Success && tx.TxHash != "" && tx.Height > 0 && strings.Contains(tx.Log, code)
}
