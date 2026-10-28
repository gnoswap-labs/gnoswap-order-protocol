package main

import (
	"fmt"
	"math"
	"strconv"
)

func validReceipt(tx TxResult) error {
	if !tx.Success || tx.TxHash == "" || tx.Height <= 0 {
		return fmt.Errorf("expected successful committed transaction receipt, got %+v", tx)
	}
	return nil
}

func validFillReceipt(fill Fill, mustComplete bool) error {
	if err := validReceipt(fill.Receipt); err != nil {
		return fmt.Errorf("fill %d: %w", fill.OrderID, err)
	}
	if !fill.Receipt.hasEvent("LimitOrderFilled",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		eventAttribute{Key: "routeArr", Value: fill.RouteArr},
		eventAttribute{Key: "quoteArr", Value: fill.QuoteArr},
		eventAttribute{Key: "amountIn", Value: strconv.FormatInt(fill.SelectedInput, 10)},
		eventAttribute{Key: "routerNetOutput", Value: strconv.FormatInt(fill.QuotedOut, 10)},
		eventAttribute{Key: "userOutput", Value: strconv.FormatInt(fill.ExpectedUserNet, 10)},
		eventAttribute{Key: "executionFee", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		eventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}) {
		return fmt.Errorf("fill %d receipt does not confirm route, quote, amounts, and snapshotted execution fee: %+v", fill.OrderID, fill.Receipt)
	}
	if fill.ExpectedExecutionFee > 0 && !fill.Receipt.hasEvent("LimitExecutionFeeCollected",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		eventAttribute{Key: "executionFeeAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		eventAttribute{Key: "forwardedAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		eventAttribute{Key: "pendingAmount", Value: "0"}) {
		return fmt.Errorf("fill %d receipt does not confirm execution fee settlement: %+v", fill.OrderID, fill.Receipt)
	}
	if mustComplete && !fill.Receipt.hasEvent("LimitOrderCompleted",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		eventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}) {
		return fmt.Errorf("final fill receipt lacks LimitOrderCompleted with the cumulative execution fee: %+v", fill.Receipt)
	}
	return nil
}

func requireBalanceDelta(label string, before, after, expected int64) error {
	if before > math.MaxInt64-expected && expected > 0 {
		return fmt.Errorf("%s balance delta overflows", label)
	}
	if after-before != expected {
		return fmt.Errorf("%s balance delta is %d, expected %d (before=%d after=%d)", label, after-before, expected, before, after)
	}
	return nil
}
