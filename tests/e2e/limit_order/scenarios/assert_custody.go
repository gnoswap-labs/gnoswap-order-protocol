package scenarios

import (
	"encoding/json"
	"fmt"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

func requireCustodyOrderCreated(receipt chainclient.TxResult, order chainclient.Order) error {
	return requireCustodyEvent(receipt, "LimitOrderCreated",
		chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(order.ID, 10)},
		chainclient.EventAttribute{Key: "owner", Value: order.Owner},
		chainclient.EventAttribute{Key: "executionFeeRate", Value: strconv.FormatInt(order.ExecutionFeeRate, 10)},
	)
}

func custodyRequireOrderQuote(fill keeperrun.Fill, order chainclient.Order) error {
	expectedRoute := order.TokenIn + ":" + order.TokenOut + ":500"
	if fill.RouteArr != expectedRoute || fill.QuoteArr != "100" {
		return fmt.Errorf("Keeper fill for order %d did not use its real direction-specific route and quote: route=%q quote=%q expectedRoute=%q expectedQuote=%q",
			fill.OrderID, fill.RouteArr, fill.QuoteArr, expectedRoute, "100")
	}
	return nil
}

func requireDeferredCustodyFill(fill keeperrun.Fill, order chainclient.Order, pendingBefore, pendingAfter int64) error {
	if err := validReceipt(fill.Receipt); err != nil {
		return fmt.Errorf("deferred fill %d: %w", fill.OrderID, err)
	}
	if fill.OrderID != order.ID || fill.ExpectedExecutionFee <= 0 || fill.SelectedInput <= 0 || fill.QuotedOut <= 0 || fill.ExpectedUserNet <= 0 {
		return fmt.Errorf("deferred fill has invalid amounts or order identity: fill=%+v order=%+v", fill, order)
	}
	if err := custodyRequireOrderQuote(fill, order); err != nil {
		return err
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
		return fmt.Errorf("deferred fill %d receipt does not match its route and amounts: %+v", fill.OrderID, fill.Receipt)
	}
	if err := requireCustodyEvent(fill.Receipt, "LimitOrderFilled", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}); err != nil {
		return err
	}
	if pendingAfter != pendingBefore+fill.ExpectedExecutionFee {
		return fmt.Errorf("deferred fill %d pending-execution-fee arithmetic mismatch: before=%d executionFee=%d after=%d", fill.OrderID, pendingBefore, fill.ExpectedExecutionFee, pendingAfter)
	}
	if err := requireCustodyEvent(fill.Receipt, "LimitExecutionFeeCollected",
		chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		chainclient.EventAttribute{Key: "tokenPath", Value: order.TokenOut},
		chainclient.EventAttribute{Key: "executionFeeAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		chainclient.EventAttribute{Key: "forwardedAmount", Value: "0"},
		chainclient.EventAttribute{Key: "pendingAmount", Value: strconv.FormatInt(pendingAfter, 10)},
	); err != nil {
		return err
	}
	if fill.Receipt.HasEvent("LimitOrderCompleted", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}) {
		return fmt.Errorf("deferred partial fill %d unexpectedly completed the order", fill.OrderID)
	}
	return nil
}

func requireCollectedCustodyFill(fill keeperrun.Fill, order chainclient.Order, forwarded int64, mustComplete bool) error {
	if err := validReceipt(fill.Receipt); err != nil {
		return fmt.Errorf("collected fill %d: %w", fill.OrderID, err)
	}
	if fill.OrderID != order.ID || fill.SelectedInput <= 0 || fill.QuotedOut <= 0 || fill.ExpectedUserNet <= 0 || fill.ExpectedExecutionFee < 0 {
		return fmt.Errorf("collected fill has invalid amounts or order identity: fill=%+v order=%+v", fill, order)
	}
	if err := custodyRequireOrderQuote(fill, order); err != nil {
		return err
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
		return fmt.Errorf("collected fill %d receipt does not match its route and amounts: %+v", fill.OrderID, fill.Receipt)
	}
	if err := requireCustodyEvent(fill.Receipt, "LimitOrderFilled", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}); err != nil {
		return err
	}
	if forwarded > 0 {
		if err := requireCustodyEvent(fill.Receipt, "LimitExecutionFeeCollected",
			chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
			chainclient.EventAttribute{Key: "tokenPath", Value: order.TokenOut},
			chainclient.EventAttribute{Key: "executionFeeAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
			chainclient.EventAttribute{Key: "forwardedAmount", Value: strconv.FormatInt(forwarded, 10)},
			chainclient.EventAttribute{Key: "pendingAmount", Value: "0"},
		); err != nil {
			return err
		}
	} else if fill.Receipt.HasEvent("LimitExecutionFeeCollected", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}) {
		return fmt.Errorf("zero-fee resumed fill %d emitted an unexpected execution-fee collection event", fill.OrderID)
	}
	if mustComplete {
		if err := requireCustodyEvent(fill.Receipt, "LimitOrderCompleted",
			chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
			chainclient.EventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}); err != nil {
			return err
		}
	} else if fill.Receipt.HasEvent("LimitOrderCompleted", chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}) {
		return fmt.Errorf("nonterminal resumed fill %d unexpectedly completed the order", fill.OrderID)
	}
	return nil
}

func requireCustodyEvent(receipt chainclient.TxResult, eventType string, identity chainclient.EventAttribute, expected ...chainclient.EventAttribute) error {
	if err := validReceipt(receipt); err != nil {
		return err
	}
	var events []chainclient.ReceiptEvent
	if err := json.Unmarshal(receipt.Events, &events); err != nil {
		return fmt.Errorf("decode %s receipt events: %w", eventType, err)
	}
	count := 0
	for _, event := range events {
		if event.Type != eventType {
			continue
		}
		for _, attribute := range event.Attributes {
			if attribute.Key == identity.Key && attribute.Value == identity.Value {
				count++
				break
			}
		}
	}
	if count != 1 || !receipt.HasEvent(eventType, expected...) {
		return fmt.Errorf("receipt must contain exactly one %s event for %s=%s with expected attributes %v: %+v", eventType, identity.Key, identity.Value, expected, receipt)
	}
	return nil
}

func custodyAssertIndexes(snapshot custodySnapshot, globalSize, ownerSize int64, alicePresent, bobPresent bool) error {
	if snapshot.GlobalIndexSize != globalSize || snapshot.OwnerIndexSize != ownerSize ||
		snapshot.AliceGlobal != alicePresent || snapshot.AliceOwner != alicePresent ||
		snapshot.BobGlobal != bobPresent || snapshot.BobOwner != bobPresent {
		return fmt.Errorf("global and owner indexes disagree with expected live orders: expected=(%d,%d,%t,%t) actual=%+v", globalSize, ownerSize, alicePresent, bobPresent, snapshot)
	}
	return nil
}

func custodyNoTransientAllowances(snapshot custodySnapshot) error {
	if snapshot.FooRouterAllowance != 0 || snapshot.BarRouterAllowance != 0 ||
		snapshot.FooProtocolFeeAllowance != 0 || snapshot.BarProtocolFeeAllowance != 0 {
		return fmt.Errorf("Limit custody retained a transient Router or ProtocolFee allowance: %+v", snapshot)
	}
	return nil
}

func assertCustodyBalanceEquation(initial, current custodySnapshot, alice, bob *chainclient.Order) error {
	fooPrincipal, barPrincipal := int64(0), int64(0)
	for _, order := range []*chainclient.Order{alice, bob} {
		if order == nil {
			continue
		}
		switch order.TokenIn {
		case "gno.land/r/onbloc/foo.FOO":
			fooPrincipal += order.RemainingInput
		case "gno.land/r/onbloc/bar.BAR":
			barPrincipal += order.RemainingInput
		default:
			return fmt.Errorf("unexpected input token in shared custody order %d: %s", order.ID, order.TokenIn)
		}
	}
	expectedFoo := initial.FooCustody + current.FooPendingExecutionFee - initial.FooPendingExecutionFee + fooPrincipal
	expectedBar := initial.BarCustody + current.BarPendingExecutionFee - initial.BarPendingExecutionFee + barPrincipal
	if current.FooCustody != expectedFoo || current.BarCustody != expectedBar {
		return fmt.Errorf("Limit custody does not reconcile to remaining principals plus pending execution fees (no explicit donations): expected FOO=%d BAR=%d, actual FOO=%d BAR=%d, principals=(%d,%d), pending=(%d,%d)",
			expectedFoo, expectedBar, current.FooCustody, current.BarCustody, fooPrincipal, barPrincipal, current.FooPendingExecutionFee, current.BarPendingExecutionFee)
	}
	return nil
}

func custodyAssertNoProtocolFeeTransfer(current, initial custodySnapshot, phase string) error {
	if custodyProtocolFeeLedger(current, "foo") != custodyProtocolFeeLedger(initial, "foo") ||
		custodyProtocolFeeLedger(current, "bar") != custodyProtocolFeeLedger(initial, "bar") ||
		current.FooProtocolFeeDevOps != initial.FooProtocolFeeDevOps ||
		current.FooProtocolFeeGovStaker != initial.FooProtocolFeeGovStaker ||
		current.BarProtocolFeeDevOps != initial.BarProtocolFeeDevOps ||
		current.BarProtocolFeeGovStaker != initial.BarProtocolFeeGovStaker ||
		current.FooProtocolFeeBalance != initial.FooProtocolFeeBalance ||
		current.BarProtocolFeeBalance != initial.BarProtocolFeeBalance {
		return fmt.Errorf("protocol-fee ledger or token balances changed during %s: initial=%+v current=%+v", phase, initial, current)
	}
	return nil
}

func custodyAssertForwardedFeeDelta(before, after custodySnapshot, expected int64) error {
	barDevOpsDelta := after.BarProtocolFeeDevOps - before.BarProtocolFeeDevOps
	barGovStakerDelta := after.BarProtocolFeeGovStaker - before.BarProtocolFeeGovStaker
	fooDevOpsDelta := after.FooProtocolFeeDevOps - before.FooProtocolFeeDevOps
	fooGovStakerDelta := after.FooProtocolFeeGovStaker - before.FooProtocolFeeGovStaker
	barLedgerDelta := barDevOpsDelta + barGovStakerDelta
	fooLedgerDelta := fooDevOpsDelta + fooGovStakerDelta
	barBalanceDelta := after.BarProtocolFeeBalance - before.BarProtocolFeeBalance
	fooBalanceDelta := after.FooProtocolFeeBalance - before.FooProtocolFeeBalance
	if barLedgerDelta != expected || barDevOpsDelta < 0 || barGovStakerDelta < 0 || barBalanceDelta != expected ||
		fooLedgerDelta != 0 || fooDevOpsDelta != 0 || fooGovStakerDelta != 0 || fooBalanceDelta != 0 {
		return fmt.Errorf("forwarded protocol fee does not reconcile exactly once: expected BAR=%d ledger=%d (devOps=%d govStaker=%d) tokenBalance=%d; unexpected FOO ledger=%d (devOps=%d govStaker=%d) tokenBalance=%d",
			expected, barLedgerDelta, barDevOpsDelta, barGovStakerDelta, barBalanceDelta,
			fooLedgerDelta, fooDevOpsDelta, fooGovStakerDelta, fooBalanceDelta)
	}
	return nil
}

func custodyProtocolFeeLedger(snapshot custodySnapshot, token string) int64 {
	if token == "foo" {
		return snapshot.FooProtocolFeeDevOps + snapshot.FooProtocolFeeGovStaker
	}
	return snapshot.BarProtocolFeeDevOps + snapshot.BarProtocolFeeGovStaker
}

func custodyAssertKeeperUnchanged(h *scenarioHarness, before chainclient.Balances) error {
	keeperAfter, err := custodyAccountBalances(h.admin, h.accounts.Keeper)
	if err != nil {
		return err
	}
	if keeperAfter != before {
		return fmt.Errorf("Keeper received an unexpected token windfall: before=%+v after=%+v", before, keeperAfter)
	}
	return nil
}

func custodyRequireDelta(label string, before, after, expected int64) error {
	return requireBalanceDelta(label, before, after, expected)
}
