package scenarios

import (
	"fmt"
	"math"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

func validReceipt(tx chainclient.TxResult) error {
	if !tx.Success || tx.TxHash == "" || tx.Height <= 0 {
		return fmt.Errorf("expected successful committed transaction receipt, got %+v", tx)
	}
	return nil
}

func validFillReceipt(fill keeperrun.Fill, mustComplete bool) error {
	if err := validReceipt(fill.Receipt); err != nil {
		return fmt.Errorf("fill %d: %w", fill.OrderID, err)
	}
	if !fill.Receipt.HasEvent("LimitOrderFilled",
		chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		chainclient.EventAttribute{Key: "routeArr", Value: fill.RouteArr},
		chainclient.EventAttribute{Key: "quoteArr", Value: fill.QuoteArr},
		chainclient.EventAttribute{Key: "amountIn", Value: strconv.FormatInt(fill.SelectedInput, 10)},
		chainclient.EventAttribute{Key: "routerNetOutput", Value: strconv.FormatInt(fill.QuotedOut, 10)},
		chainclient.EventAttribute{Key: "userOutput", Value: strconv.FormatInt(fill.ExpectedUserNet, 10)},
		chainclient.EventAttribute{Key: "executionFee", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		chainclient.EventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}) {
		return fmt.Errorf("fill %d receipt does not confirm route, quote, amounts, and snapshotted execution fee: %+v", fill.OrderID, fill.Receipt)
	}
	if fill.ExpectedExecutionFee > 0 && !fill.Receipt.HasEvent("LimitExecutionFeeCollected",
		chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		chainclient.EventAttribute{Key: "executionFeeAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		chainclient.EventAttribute{Key: "forwardedAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		chainclient.EventAttribute{Key: "pendingAmount", Value: "0"}) {
		return fmt.Errorf("fill %d receipt does not confirm execution fee settlement: %+v", fill.OrderID, fill.Receipt)
	}
	if mustComplete && !fill.Receipt.HasEvent("LimitOrderCompleted",
		chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		chainclient.EventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}) {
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
