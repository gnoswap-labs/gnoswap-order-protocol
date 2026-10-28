package main

import (
	"cmp"
	"fmt"
	"log"
	"math/big"
	"slices"
	"strconv"
)

const (
	keeperPageSize             = 100
	keeperMaxCandidateAttempts = 64
	keeperBPS                  = int64(10_000)
)

type Fill struct {
	OrderID         uint64   `json:"orderId"`
	SelectedInput   int64    `json:"selectedInput"`
	QuotedOut       int64    `json:"quotedOut"`
	ExpectedUserNet int64    `json:"expectedUserNet"`
	ExpectedFee     int64    `json:"expectedFee"`
	RouteArr        string   `json:"routeArr"`
	QuoteArr        string   `json:"quoteArr"`
	TxHash          string   `json:"txHash"`
	Height          int64    `json:"height"`
	Receipt         TxResult `json:"receipt"`
}

type priorityOrder struct {
	order      Order
	ratioNum   *big.Int
	ratioDenom *big.Int
}

func runKeeperOnce(chain *Chain, maxInput uint64) ([]Fill, error) {
	if chain == nil {
		return nil, fmt.Errorf("run keeper: chain is nil")
	}
	orders, err := allKeeperOrders(chain)
	if err != nil {
		return nil, err
	}
	var info Info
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
		var currentInfo Info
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
		var chosen Quote
		var expectedFee, expectedUserNet int64
		lastRejection := ""
		for attempt := 1; attempt <= keeperMaxCandidateAttempts && candidate > 0; attempt++ {
			quote, err := chain.QueryQuote(order.ID, int64(candidate))
			if err != nil {
				return fills, fmt.Errorf("quote order %d input %d: %w", order.ID, candidate, err)
			}
			minimum, err := keeperMinimumNet(*order, int64(candidate))
			if err != nil {
				return fills, fmt.Errorf("calculate order %d minimum net: %w", order.ID, err)
			}
			fee, err := keeperExpectedFee(*order, quote.RouterNetOutput)
			if err != nil {
				return fills, fmt.Errorf("calculate order %d execution fee: %w", order.ID, err)
			}
			userNet := quote.RouterNetOutput - fee
			reason := "executable"
			switch {
			case quote.Error != "":
				reason = "quote_error"
			case quote.AmountIn != int64(candidate):
				reason = "quote_amount_mismatch"
			case quote.RouterNetOutput <= fee || userNet < minimum:
				reason = "minimum_net_not_met"
			}
			log.Printf("event=candidate_quote orderId=%d candidateInput=%d quotedOutput=%d minimumNet=%d fee=%d reason=%q",
				order.ID, candidate, quote.RouterNetOutput, minimum, fee, reason)
			if reason == "executable" {
				chosen, expectedFee, expectedUserNet = quote, fee, userNet
				break
			}
			lastRejection = reason
			candidate /= 2
		}
		if chosen.AmountIn == 0 {
			log.Printf("event=skip orderId=%d reason=no_executable_candidate rejection=%q", order.ID, lastRejection)
			continue
		}
		tx, err := chain.Call(adapterPath, "ExecuteOrder", strconv.FormatUint(order.ID, 10), strconv.FormatInt(chosen.AmountIn, 10), chosen.RouteArr, chosen.QuoteArr)
		if err != nil {
			return fills, fmt.Errorf("execute order %d input %d: %w", order.ID, chosen.AmountIn, err)
		}
		if !tx.hasEvent("LimitOrderFilled") {
			return fills, fmt.Errorf("execute order %d receipt lacks LimitOrderFilled event", order.ID)
		}
		fill := Fill{
			OrderID: order.ID, SelectedInput: chosen.AmountIn, QuotedOut: chosen.RouterNetOutput,
			ExpectedUserNet: expectedUserNet, ExpectedFee: expectedFee, RouteArr: chosen.RouteArr,
			QuoteArr: chosen.QuoteArr, TxHash: tx.TxHash, Height: tx.Height, Receipt: tx,
		}
		fills = append(fills, fill)
		log.Printf("event=fill orderId=%d selectedInput=%d quotedOut=%d userNet=%d fee=%d txHash=%q height=%d",
			fill.OrderID, fill.SelectedInput, fill.QuotedOut, fill.ExpectedUserNet, fill.ExpectedFee, fill.TxHash, fill.Height)
	}
	return fills, nil
}

func allKeeperOrders(chain *Chain) ([]Order, error) {
	orders := make([]Order, 0)
	var cursor uint64
	for {
		var page OrderPage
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

func newPriorityOrder(order Order) (priorityOrder, error) {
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

func keeperMinimumNet(order Order, amountIn int64) (int64, error) {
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

func keeperExpectedFee(order Order, routerOutput int64) (int64, error) {
	if routerOutput < 0 || order.ExecutionFeeBps < 0 || order.ExecutionFeeBps > 50 {
		return 0, fmt.Errorf("invalid fee terms for order %d", order.ID)
	}
	var cumulativeGross, cumulativeFee big.Int
	cumulativeGross.Add(big.NewInt(order.GrossOutput), big.NewInt(routerOutput))
	cumulativeFee.Mul(&cumulativeGross, big.NewInt(order.ExecutionFeeBps))
	cumulativeFee.Quo(&cumulativeFee, big.NewInt(keeperBPS))
	cumulativeFee.Sub(&cumulativeFee, big.NewInt(order.ExecutionFee))
	if !cumulativeFee.IsInt64() || cumulativeFee.Sign() < 0 {
		return 0, fmt.Errorf("invalid cumulative execution fee for order %d", order.ID)
	}
	return cumulativeFee.Int64(), nil
}
