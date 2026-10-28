package scenarios

import (
	"context"
	"fmt"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

const (
	custodyOrderInput  int64  = 4_000_000
	custodyOrderOutput int64  = 2_000_000
	custodySlippageBps int64  = 1_000
	custodyFirstInput  uint64 = 1_000_000
	custodyMixedInput  uint64 = 500_000
)

func runSharedCustodyScenario(_ context.Context, h *scenarioHarness) (map[string]any, error) {
	story, err := openSharedCustodyStory(h)
	if err != nil {
		return nil, err
	}
	defer story.bob.Close()

	if err := configureSharedCustodyAndHaltFees(story); err != nil {
		return nil, err
	}
	if err := aliceDepositsAndPartiallyFillsWhileFeesHalted(story); err != nil {
		return nil, err
	}
	if err := bobDepositsAndBothOrdersPartiallyFill(story); err != nil {
		return nil, err
	}
	if err := bobCancelsWithoutChangingAliceOrFees(story); err != nil {
		return nil, err
	}
	if err := resumeFeesAndCompleteAlice(story); err != nil {
		return nil, err
	}
	if err := assertFinalSharedCustodyBalancesAndNoOp(story); err != nil {
		return nil, err
	}
	return sharedCustodyReport(story), nil
}

// Configure independent Router fees away, prove the shared book is empty, and halt Limit fee collection.
func configureSharedCustodyAndHaltFees(story *sharedCustodyStory) error {
	h := story.h
	routerConfig, err := h.admin.Call("gno.land/r/gnoswap/router", "SetSwapFee", "0")
	if err != nil {
		return fmt.Errorf("isolate Limit fee accounting: %w", err)
	}
	h.transactions = append(h.transactions, routerConfig)

	balancesBefore, err := h.balances()
	if err != nil {
		return err
	}
	story.aliceBefore = balancesBefore["alice"]
	story.keeperBefore = balancesBefore["keeper"]
	story.bobBefore, err = custodyAccountBalances(h.admin, story.bob.Address.String())
	if err != nil {
		return err
	}
	story.initial, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, 1, 2)
	if err != nil {
		return err
	}
	if story.initial.ProtocolFeeHalted || story.initial.GlobalIndexSize != 0 || story.initial.OwnerIndexSize != 0 ||
		story.initial.FooPendingExecutionFee != 0 || story.initial.BarPendingExecutionFee != 0 || story.initial.FooCustody != 0 || story.initial.BarCustody != 0 {
		return fmt.Errorf("shared custody scenario requires empty initial custody and indexes: %+v", story.initial)
	}
	if err := custodyNoTransientAllowances(story.initial); err != nil {
		return err
	}
	if story.bobBefore.Bar < custodyOrderInput {
		return fmt.Errorf("Bob is not funded with enough BAR for his order: balance=%d required=%d", story.bobBefore.Bar, custodyOrderInput)
	}

	haltReceipt, err := h.admin.Call("gno.land/r/gnoswap/halt/v1", "SetOperationStatus", "protocol_fee", "true")
	if err != nil {
		return fmt.Errorf("halt protocol-fee collection: %w", err)
	}
	if err := validReceipt(haltReceipt); err != nil {
		return err
	}
	story.protocolFeeHalt = haltReceipt
	h.transactions = append(h.transactions, haltReceipt)
	halted, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, 1, 2)
	if err != nil {
		return err
	}
	if !halted.ProtocolFeeHalted {
		return fmt.Errorf("protocol-fee collection did not enter the halted state: %+v", halted)
	}
	return nil
}

// Alice escrows FOO and gets one partial real Keeper fill; the halted BAR fee stays pending.
func aliceDepositsAndPartiallyFillsWhileFeesHalted(story *sharedCustodyStory) error {
	h := story.h
	var err error
	story.aliceOrder, story.aliceCreationReceipt, err = h.createOrder(h.alice, orderTerms{
		tokenIn:      h.info.FooPath,
		tokenOut:     h.info.BarPath,
		makingAmount: custodyOrderInput,
		takingAmount: custodyOrderOutput,
		slippageBps:  custodySlippageBps,
		expiresAt:    0,
	})
	if err != nil {
		return fmt.Errorf("create Alice FOO-to-BAR order: %w", err)
	}
	if err := requireCustodyOrderCreated(story.aliceCreationReceipt, story.aliceOrder); err != nil {
		return err
	}

	story.alicePartial, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, 2)
	if err != nil {
		return err
	}
	if err := custodyNoTransientAllowances(story.alicePartial); err != nil {
		return err
	}
	if err := custodyAssertIndexes(story.alicePartial, 1, 1, true, false); err != nil {
		return err
	}
	aliceActive, err := h.admin.QueryOrder(story.aliceOrder.ID)
	if err != nil {
		return err
	}
	if err := assertCustodyBalanceEquation(story.initial, story.alicePartial, aliceActive, nil); err != nil {
		return err
	}

	aliceFirstFills, err := h.keeperPass(custodyFirstInput)
	if err != nil {
		return fmt.Errorf("Keeper's first Alice partial pass: %w", err)
	}
	if len(aliceFirstFills) != 1 || aliceFirstFills[0].OrderID != story.aliceOrder.ID {
		return fmt.Errorf("first Keeper pass must partially fill only Alice's order: %+v", aliceFirstFills)
	}
	story.aliceFirstFill = aliceFirstFills[0]
	if story.aliceFirstFill.SelectedInput <= 0 || story.aliceFirstFill.SelectedInput >= story.aliceOrder.MakingAmount {
		return fmt.Errorf("Alice's first Keeper fill was not partial: %+v", story.aliceFirstFill)
	}
	if err := requireDeferredCustodyFill(story.aliceFirstFill, story.aliceOrder, story.initial.BarPendingExecutionFee, story.initial.BarPendingExecutionFee+story.aliceFirstFill.ExpectedExecutionFee); err != nil {
		return err
	}

	aliceAfterFirst, err := h.admin.QueryOrder(story.aliceOrder.ID)
	if err != nil {
		return err
	}
	if aliceAfterFirst == nil || aliceAfterFirst.Status != "PARTIALLY_FILLED" ||
		aliceAfterFirst.FilledInput != story.aliceFirstFill.SelectedInput ||
		aliceAfterFirst.RemainingInput != story.aliceOrder.MakingAmount-story.aliceFirstFill.SelectedInput ||
		aliceAfterFirst.GrossOutput != story.aliceFirstFill.QuotedOut ||
		aliceAfterFirst.ExecutionFee != story.aliceFirstFill.ExpectedCumulativeExecutionFee {
		return fmt.Errorf("Alice's deferred partial order state is inconsistent with the committed Keeper fill: %+v", aliceAfterFirst)
	}
	story.alicePartial, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, 2)
	if err != nil {
		return err
	}
	if !story.alicePartial.ProtocolFeeHalted || story.alicePartial.BarPendingExecutionFee <= 0 || story.alicePartial.FooPendingExecutionFee != 0 {
		return fmt.Errorf("halted Alice fill did not create pending BAR execution fees only: %+v", story.alicePartial)
	}
	if err := custodyNoTransientAllowances(story.alicePartial); err != nil {
		return err
	}
	if err := custodyAssertIndexes(story.alicePartial, 1, 1, true, false); err != nil {
		return err
	}
	if err := assertCustodyBalanceEquation(story.initial, story.alicePartial, aliceAfterFirst, nil); err != nil {
		return err
	}
	if err := custodyAssertNoProtocolFeeTransfer(story.alicePartial, story.initial, "Alice's halted partial fill"); err != nil {
		return err
	}

	aliceAfterFirstBalances, err := h.balances()
	if err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice FOO after first partial", story.aliceBefore.Foo, aliceAfterFirstBalances["alice"].Foo, -custodyOrderInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice BAR after first partial", story.aliceBefore.Bar, aliceAfterFirstBalances["alice"].Bar, story.aliceFirstFill.ExpectedUserNet); err != nil {
		return err
	}
	bobAfterFirst, err := custodyAccountBalances(h.admin, story.bob.Address.String())
	if err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob BAR during Alice's first partial fill", story.bobBefore.Bar, bobAfterFirst.Bar, 0); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob FOO during Alice's first partial fill", story.bobBefore.Foo, bobAfterFirst.Foo, 0); err != nil {
		return err
	}
	return custodyAssertKeeperUnchanged(h, story.keeperBefore)
}

// Bob deposits the opposite BAR principal, then one Keeper pass partially fills both directions.
func bobDepositsAndBothOrdersPartiallyFill(story *sharedCustodyStory) error {
	h := story.h
	bobApproval, err := story.bob.Call(chainclient.BarPath, "Approve", h.info.Escrow, strconv.FormatInt(custodyOrderInput, 10))
	if err != nil {
		return fmt.Errorf("approve Bob's BAR principal for Limit custody: %w", err)
	}
	if err := validReceipt(bobApproval); err != nil {
		return err
	}
	story.bobApprovalReceipt = bobApproval
	h.transactions = append(h.transactions, bobApproval)
	bobAllowance, err := queryCustodyAllowance(h.admin, "bar", story.bob.Address.String(), h.info.Escrow)
	if err != nil {
		return err
	}
	if bobAllowance != custodyOrderInput {
		return fmt.Errorf("Bob's committed BAR approval is %d, expected %d", bobAllowance, custodyOrderInput)
	}

	story.bobOrder, story.bobCreationReceipt, err = h.createOrder(story.bob, orderTerms{
		tokenIn:      h.info.BarPath,
		tokenOut:     h.info.FooPath,
		makingAmount: custodyOrderInput,
		takingAmount: custodyOrderOutput,
		slippageBps:  custodySlippageBps,
		expiresAt:    0,
	})
	if err != nil {
		return fmt.Errorf("create Bob BAR-to-FOO order: %w", err)
	}
	if err := requireCustodyOrderCreated(story.bobCreationReceipt, story.bobOrder); err != nil {
		return err
	}
	bobAllowance, err = queryCustodyAllowance(h.admin, "bar", story.bob.Address.String(), h.info.Escrow)
	if err != nil {
		return err
	}
	if bobAllowance != 0 {
		return fmt.Errorf("Bob's exact BAR approval was not consumed by his principal deposit: remaining allowance=%d", bobAllowance)
	}

	story.bothOrders, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, story.bobOrder.ID)
	if err != nil {
		return err
	}
	if story.bothOrders.BarPendingExecutionFee != story.alicePartial.BarPendingExecutionFee || story.bothOrders.FooPendingExecutionFee != 0 {
		return fmt.Errorf("Bob's BAR principal changed Alice's pending BAR execution fee: before=%+v after=%+v", story.alicePartial, story.bothOrders)
	}
	if err := custodyNoTransientAllowances(story.bothOrders); err != nil {
		return err
	}
	if err := custodyAssertIndexes(story.bothOrders, 2, 2, true, true); err != nil {
		return err
	}
	aliceActive, err := h.admin.QueryOrder(story.aliceOrder.ID)
	if err != nil {
		return err
	}
	bobActive, err := h.admin.QueryOrder(story.bobOrder.ID)
	if err != nil {
		return err
	}
	if err := assertCustodyBalanceEquation(story.initial, story.bothOrders, aliceActive, bobActive); err != nil {
		return err
	}
	bothBalances, err := h.balances()
	if err != nil {
		return err
	}
	bobAfterDeposit, err := custodyAccountBalances(h.admin, story.bob.Address.String())
	if err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice FOO while Bob deposits BAR", story.aliceBefore.Foo, bothBalances["alice"].Foo, -custodyOrderInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice BAR while Bob deposits BAR", story.aliceBefore.Bar, bothBalances["alice"].Bar, story.aliceFirstFill.ExpectedUserNet); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob BAR principal deposit", story.bobBefore.Bar, bobAfterDeposit.Bar, -custodyOrderInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob FOO before execution", story.bobBefore.Foo, bobAfterDeposit.Foo, 0); err != nil {
		return err
	}
	if err := custodyAssertKeeperUnchanged(h, story.keeperBefore); err != nil {
		return err
	}

	story.mixedBookFills, err = h.keeperPass(custodyMixedInput)
	if err != nil {
		return fmt.Errorf("Keeper mixed-owner partial pass: %w", err)
	}
	if len(story.mixedBookFills) != 2 {
		return fmt.Errorf("mixed-owner Keeper pass must process both eligible reverse-direction orders, got %+v", story.mixedBookFills)
	}
	ordersByID := map[uint64]chainclient.Order{story.aliceOrder.ID: story.aliceOrder, story.bobOrder.ID: story.bobOrder}
	pendingExecutionFeeByToken := map[string]int64{
		h.info.FooPath: story.bothOrders.FooPendingExecutionFee,
		h.info.BarPath: story.bothOrders.BarPendingExecutionFee,
	}
	fillsByID := make(map[uint64]keeperrun.Fill, len(story.mixedBookFills))
	for _, fill := range story.mixedBookFills {
		order, exists := ordersByID[fill.OrderID]
		if !exists {
			return fmt.Errorf("mixed-owner Keeper pass filled unexpected order %d", fill.OrderID)
		}
		if _, duplicate := fillsByID[fill.OrderID]; duplicate {
			return fmt.Errorf("mixed-owner Keeper pass filled order %d more than once", fill.OrderID)
		}
		if fill.SelectedInput <= 0 || fill.SelectedInput >= order.RemainingInput {
			return fmt.Errorf("mixed-owner Keeper fill was not partial for order %d: %+v", fill.OrderID, fill)
		}
		executionFeeBefore := pendingExecutionFeeByToken[order.TokenOut]
		if err := requireDeferredCustodyFill(fill, order, executionFeeBefore, executionFeeBefore+fill.ExpectedExecutionFee); err != nil {
			return err
		}
		pendingExecutionFeeByToken[order.TokenOut] = executionFeeBefore + fill.ExpectedExecutionFee
		fillsByID[fill.OrderID] = fill
	}
	aliceMixedFill, aliceFilled := fillsByID[story.aliceOrder.ID]
	bobMixedFill, bobFilled := fillsByID[story.bobOrder.ID]
	if !aliceFilled || !bobFilled {
		return fmt.Errorf("mixed-owner Keeper pass did not execute both directions: %+v", fillsByID)
	}
	if aliceMixedFill.ExpectedExecutionFee <= 0 || bobMixedFill.ExpectedExecutionFee <= 0 {
		return fmt.Errorf("both token directions must accrue positive deferred execution fees: Alice=%+v Bob=%+v", aliceMixedFill, bobMixedFill)
	}
	story.aliceMixedFill = aliceMixedFill
	story.bobMixedFill = bobMixedFill

	aliceActive, err = h.admin.QueryOrder(story.aliceOrder.ID)
	if err != nil {
		return err
	}
	bobActive, err = h.admin.QueryOrder(story.bobOrder.ID)
	if err != nil {
		return err
	}
	if aliceActive == nil || bobActive == nil || aliceActive.RemainingInput <= 0 || bobActive.RemainingInput <= 0 {
		return fmt.Errorf("Keeper partial fills must leave both principals open for subsequent isolation checks: Alice=%+v Bob=%+v", aliceActive, bobActive)
	}
	story.mixedOwnerPartials, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, story.bobOrder.ID)
	if err != nil {
		return err
	}
	if story.mixedOwnerPartials.BarPendingExecutionFee != story.bothOrders.BarPendingExecutionFee+story.aliceMixedFill.ExpectedExecutionFee ||
		story.mixedOwnerPartials.FooPendingExecutionFee != story.bobMixedFill.ExpectedExecutionFee || !story.mixedOwnerPartials.ProtocolFeeHalted {
		return fmt.Errorf("mixed-owner deferred execution fees do not reconcile by output token: %+v", story.mixedOwnerPartials)
	}
	if err := custodyNoTransientAllowances(story.mixedOwnerPartials); err != nil {
		return err
	}
	if err := custodyAssertIndexes(story.mixedOwnerPartials, 2, 2, true, true); err != nil {
		return err
	}
	if err := assertCustodyBalanceEquation(story.initial, story.mixedOwnerPartials, aliceActive, bobActive); err != nil {
		return err
	}
	if err := custodyAssertNoProtocolFeeTransfer(story.mixedOwnerPartials, story.initial, "mixed-owner halted partial fills"); err != nil {
		return err
	}
	mixedBalances, err := h.balances()
	if err != nil {
		return err
	}
	bobAfterMixed, err := custodyAccountBalances(h.admin, story.bob.Address.String())
	if err != nil {
		return err
	}
	aliceNetBeforeCancel := story.aliceFirstFill.ExpectedUserNet + story.aliceMixedFill.ExpectedUserNet
	if err := custodyRequireDelta("Alice FOO after mixed Keeper pass", story.aliceBefore.Foo, mixedBalances["alice"].Foo, -custodyOrderInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice BAR after mixed Keeper pass", story.aliceBefore.Bar, mixedBalances["alice"].Bar, aliceNetBeforeCancel); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob BAR before partial-order cancel", story.bobBefore.Bar, bobAfterMixed.Bar, -custodyOrderInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob FOO after reverse-direction Keeper fill", story.bobBefore.Foo, bobAfterMixed.Foo, story.bobMixedFill.ExpectedUserNet); err != nil {
		return err
	}
	return custodyAssertKeeperUnchanged(h, story.keeperBefore)
}

// Bob cancels only his remainder; Alice's remaining FOO principal and both fee buckets stay intact.
func bobCancelsWithoutChangingAliceOrFees(story *sharedCustodyStory) error {
	h := story.h
	bobActive, err := h.admin.QueryOrder(story.bobOrder.ID)
	if err != nil {
		return err
	}
	cancelRefund := bobActive.RemainingInput
	cancelReceipt, err := story.bob.Call(chainclient.OrderPath, "CancelOrder", strconv.FormatUint(story.bobOrder.ID, 10))
	if err != nil {
		return fmt.Errorf("cancel Bob's partially filled remainder: %w", err)
	}
	if err := requireCustodyEvent(cancelReceipt, "LimitOrderCancelled",
		chainclient.EventAttribute{Key: "orderId", Value: strconv.FormatUint(story.bobOrder.ID, 10)},
		chainclient.EventAttribute{Key: "refundIn", Value: strconv.FormatInt(cancelRefund, 10)},
		chainclient.EventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(bobActive.ExecutionFee, 10)},
		chainclient.EventAttribute{Key: "userOutput", Value: strconv.FormatInt(bobActive.GrossOutput-bobActive.ExecutionFee, 10)}); err != nil {
		return err
	}
	if cancelReceipt.HasEvent("LimitExecutionFeeCollected") {
		return fmt.Errorf("Bob's principal refund unexpectedly collected execution fees: %+v", cancelReceipt)
	}
	story.bobCancelReceipt = cancelReceipt
	h.transactions = append(h.transactions, cancelReceipt)
	bobTerminal, err := h.admin.QueryOrder(story.bobOrder.ID)
	if err != nil {
		return err
	}
	if bobTerminal != nil {
		return fmt.Errorf("partially filled and cancelled Bob order remains queryable: %+v", bobTerminal)
	}

	story.afterBobCancel, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, story.bobOrder.ID)
	if err != nil {
		return err
	}
	if story.afterBobCancel.FooPendingExecutionFee != story.mixedOwnerPartials.FooPendingExecutionFee || story.afterBobCancel.BarPendingExecutionFee != story.mixedOwnerPartials.BarPendingExecutionFee {
		return fmt.Errorf("Bob's cancellation changed either owner's pending execution fees: before=%+v after=%+v", story.mixedOwnerPartials, story.afterBobCancel)
	}
	if err := custodyNoTransientAllowances(story.afterBobCancel); err != nil {
		return err
	}
	if err := custodyAssertIndexes(story.afterBobCancel, 1, 1, true, false); err != nil {
		return err
	}
	aliceActive, err := h.admin.QueryOrder(story.aliceOrder.ID)
	if err != nil {
		return err
	}
	if aliceActive == nil || aliceActive.RemainingInput != custodyOrderInput-story.aliceFirstFill.SelectedInput-story.aliceMixedFill.SelectedInput {
		return fmt.Errorf("Bob's cancellation changed Alice's remaining FOO principal: %+v", aliceActive)
	}
	if err := assertCustodyBalanceEquation(story.initial, story.afterBobCancel, aliceActive, nil); err != nil {
		return err
	}
	if err := custodyAssertNoProtocolFeeTransfer(story.afterBobCancel, story.initial, "Bob's partial remainder cancellation"); err != nil {
		return err
	}
	bobAfterCancel, err := custodyAccountBalances(h.admin, story.bob.Address.String())
	if err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob BAR after partial remainder refund", story.bobBefore.Bar, bobAfterCancel.Bar, -story.bobMixedFill.SelectedInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob FOO after partial remainder refund", story.bobBefore.Foo, bobAfterCancel.Foo, story.bobMixedFill.ExpectedUserNet); err != nil {
		return err
	}
	aliceAfterBobCancel, err := h.balances()
	if err != nil {
		return err
	}
	aliceNetBeforeCancel := story.aliceFirstFill.ExpectedUserNet + story.aliceMixedFill.ExpectedUserNet
	if err := custodyRequireDelta("Alice FOO after Bob cancellation", story.aliceBefore.Foo, aliceAfterBobCancel["alice"].Foo, -custodyOrderInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice BAR after Bob cancellation", story.aliceBefore.Bar, aliceAfterBobCancel["alice"].Bar, aliceNetBeforeCancel); err != nil {
		return err
	}
	return custodyAssertKeeperUnchanged(h, story.keeperBefore)
}

// Resume collection and finish Alice's order, forwarding only the accumulated BAR fee bucket.
func resumeFeesAndCompleteAlice(story *sharedCustodyStory) error {
	h := story.h
	resumeReceipt, err := h.admin.Call("gno.land/r/gnoswap/halt/v1", "SetOperationStatus", "protocol_fee", "false")
	if err != nil {
		return fmt.Errorf("resume protocol-fee collection: %w", err)
	}
	if err := validReceipt(resumeReceipt); err != nil {
		return err
	}
	story.protocolFeeResume = resumeReceipt
	h.transactions = append(h.transactions, resumeReceipt)
	story.afterResume, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, story.bobOrder.ID)
	if err != nil {
		return err
	}
	if story.afterResume.ProtocolFeeHalted || story.afterResume.FooPendingExecutionFee != story.afterBobCancel.FooPendingExecutionFee || story.afterResume.BarPendingExecutionFee != story.afterBobCancel.BarPendingExecutionFee {
		return fmt.Errorf("resuming collection changed pending execution fee balances or did not clear the halt: before=%+v after=%+v", story.afterBobCancel, story.afterResume)
	}
	if err := custodyNoTransientAllowances(story.afterResume); err != nil {
		return err
	}
	if err := custodyAssertIndexes(story.afterResume, 1, 1, true, false); err != nil {
		return err
	}
	aliceActive, err := h.admin.QueryOrder(story.aliceOrder.ID)
	if err != nil {
		return err
	}
	if err := assertCustodyBalanceEquation(story.initial, story.afterResume, aliceActive, nil); err != nil {
		return err
	}
	if err := custodyAssertNoProtocolFeeTransfer(story.afterResume, story.initial, "collection resumed before the next fill"); err != nil {
		return err
	}

	stateBeforeResumeFills := story.afterResume
	story.aliceNetOutput = story.aliceFirstFill.ExpectedUserNet + story.aliceMixedFill.ExpectedUserNet
	story.aliceGrossOutput = story.aliceFirstFill.QuotedOut + story.aliceMixedFill.QuotedOut
	story.aliceExecutionFee = story.aliceFirstFill.ExpectedExecutionFee + story.aliceMixedFill.ExpectedExecutionFee
	completed := false
	for pass := range 8 {
		fills, err := h.keeperPass(0)
		if err != nil {
			return fmt.Errorf("Keeper resumed Alice completion pass %d: %w", pass+1, err)
		}
		if len(fills) == 0 {
			return fmt.Errorf("Keeper made no progress on Alice's resumed order at pass %d", pass+1)
		}
		for _, fill := range fills {
			if fill.OrderID != story.aliceOrder.ID {
				return fmt.Errorf("resumed Keeper pass filled unexpected order %d", fill.OrderID)
			}
			orderAfterFill, err := h.admin.QueryOrder(story.aliceOrder.ID)
			if err != nil {
				return err
			}
			stateBeforeForward := stateBeforeResumeFills
			forwarded := stateBeforeForward.BarPendingExecutionFee + fill.ExpectedExecutionFee
			if err := requireCollectedCustodyFill(fill, story.aliceOrder, forwarded, orderAfterFill == nil); err != nil {
				return err
			}
			if forwarded > 0 {
				story.aliceBarExecutionFeeForwarded += forwarded
			}
			story.postResumeFills = append(story.postResumeFills, fill)
			story.aliceNetOutput += fill.ExpectedUserNet
			story.aliceGrossOutput += fill.QuotedOut
			story.aliceExecutionFee += fill.ExpectedExecutionFee

			next, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, story.bobOrder.ID)
			if err != nil {
				return err
			}
			if next.ProtocolFeeHalted || next.BarPendingExecutionFee != 0 || next.FooPendingExecutionFee != story.afterResume.FooPendingExecutionFee {
				return fmt.Errorf("resumed fill did not flush only BAR pending execution fees: %+v", next)
			}
			if err := custodyNoTransientAllowances(next); err != nil {
				return err
			}
			if orderAfterFill == nil {
				if err := custodyAssertIndexes(next, 0, 0, false, false); err != nil {
					return err
				}
				completed = true
			} else if err := custodyAssertIndexes(next, 1, 1, true, false); err != nil {
				return err
			}
			if err := assertCustodyBalanceEquation(story.initial, next, orderAfterFill, nil); err != nil {
				return err
			}
			if err := custodyAssertForwardedFeeDelta(stateBeforeForward, next, forwarded); err != nil {
				return err
			}
			stateBeforeResumeFills = next
			story.completed = next
			if completed {
				break
			}
		}
		if completed {
			break
		}
	}
	if !completed || len(story.postResumeFills) == 0 {
		return fmt.Errorf("Keeper did not complete Alice's order after protocol-fee collection resumed: fills=%+v", story.postResumeFills)
	}
	if story.bobMixedFill.ExpectedExecutionFee <= 0 || story.afterResume.BarPendingExecutionFee <= 0 || story.aliceBarExecutionFeeForwarded < story.afterResume.BarPendingExecutionFee {
		return fmt.Errorf("Alice's deferred BAR execution fee was not forwarded on a resumed fill: pending=%d forwarded=%d Bob execution fee=%d", story.afterResume.BarPendingExecutionFee, story.aliceBarExecutionFeeForwarded, story.bobMixedFill.ExpectedExecutionFee)
	}
	if story.completed.BarPendingExecutionFee != 0 || story.completed.FooPendingExecutionFee != story.bobMixedFill.ExpectedExecutionFee {
		return fmt.Errorf("final shared custody retained the wrong token execution fee buckets: %+v", story.completed)
	}
	if err := custodyAssertIndexes(story.completed, 0, 0, false, false); err != nil {
		return err
	}
	if err := custodyAssertForwardedFeeDelta(story.initial, story.completed, story.aliceExecutionFee); err != nil {
		return err
	}
	return custodyAssertKeeperUnchanged(h, story.keeperBefore)
}

// Check terminal balances and prove an empty Keeper pass cannot flush fees a second time.
func assertFinalSharedCustodyBalancesAndNoOp(story *sharedCustodyStory) error {
	h := story.h
	balancesAfter, err := h.balances()
	if err != nil {
		return err
	}
	story.aliceAfter = balancesAfter["alice"]
	story.bobAfter, err = custodyAccountBalances(h.admin, story.bob.Address.String())
	if err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice final FOO input", story.aliceBefore.Foo, story.aliceAfter.Foo, -custodyOrderInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Alice final BAR net output", story.aliceBefore.Bar, story.aliceAfter.Bar, story.aliceNetOutput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob final BAR input", story.bobBefore.Bar, story.bobAfter.Bar, -story.bobMixedFill.SelectedInput); err != nil {
		return err
	}
	if err := custodyRequireDelta("Bob final FOO net output", story.bobBefore.Foo, story.bobAfter.Foo, story.bobMixedFill.ExpectedUserNet); err != nil {
		return err
	}
	aliceTerminal, err := h.admin.QueryOrder(story.aliceOrder.ID)
	if err != nil {
		return err
	}
	if aliceTerminal != nil {
		return fmt.Errorf("completed Alice order remains queryable: %+v", aliceTerminal)
	}

	noOpFills, err := h.keeperPass(0)
	if err != nil {
		return fmt.Errorf("verify no duplicate fee flush with an empty Keeper pass: %w", err)
	}
	if len(noOpFills) != 0 {
		return fmt.Errorf("empty post-completion Keeper pass produced fills: %+v", noOpFills)
	}
	story.afterNoOpKeeperPass, err = queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, story.aliceOrder.ID, story.bobOrder.ID)
	if err != nil {
		return err
	}
	if story.afterNoOpKeeperPass != story.completed {
		return fmt.Errorf("empty Keeper pass changed shared custody or protocol-fee accounting: before=%+v after=%+v", story.completed, story.afterNoOpKeeperPass)
	}
	if err := custodyAssertKeeperUnchanged(h, story.keeperBefore); err != nil {
		return err
	}
	story.keeperAfter, err = custodyAccountBalances(h.admin, h.accounts.Keeper)
	if err != nil {
		return err
	}
	if story.keeperAfter != story.keeperBefore {
		return fmt.Errorf("Keeper token balances changed despite no fee or principal entitlement: before=%+v after=%+v", story.keeperBefore, story.keeperAfter)
	}
	return nil
}

func sharedCustodyReport(story *sharedCustodyStory) map[string]any {
	return map[string]any{
		"aliceAddress":                  story.h.accounts.Alice,
		"bobAddress":                    story.h.accounts.Bob,
		"aliceOrder":                    story.aliceOrder,
		"bobOrder":                      story.bobOrder,
		"aliceCreationReceipt":          story.aliceCreationReceipt,
		"bobApprovalReceipt":            story.bobApprovalReceipt,
		"bobCreationReceipt":            story.bobCreationReceipt,
		"aliceFirstFill":                story.aliceFirstFill,
		"mixedBookFills":                story.mixedBookFills,
		"bobCancelReceipt":              story.bobCancelReceipt,
		"protocolFeeHaltReceipt":        story.protocolFeeHalt,
		"protocolFeeResumeReceipt":      story.protocolFeeResume,
		"postResumeFills":               story.postResumeFills,
		"aliceGrossOutput":              story.aliceGrossOutput,
		"aliceNetOutput":                story.aliceNetOutput,
		"bobNetOutput":                  story.bobMixedFill.ExpectedUserNet,
		"aliceExecutionFee":             story.aliceExecutionFee,
		"aliceBarExecutionFeeForwarded": story.aliceBarExecutionFeeForwarded,
		"bobPendingFooExecutionFee":     story.completed.FooPendingExecutionFee,
		"explicitDonations":             chainclient.Balances{},
		"states": map[string]custodySnapshot{
			"initial": story.initial, "alicePartial": story.alicePartial, "bothOrders": story.bothOrders,
			"mixedOwnerPartials": story.mixedOwnerPartials, "afterBobCancel": story.afterBobCancel,
			"afterResume": story.afterResume, "completed": story.completed, "afterNoOpKeeperPass": story.afterNoOpKeeperPass,
		},
		"balancesBefore": map[string]chainclient.Balances{"alice": story.aliceBefore, "bob": story.bobBefore, "keeper": story.keeperBefore},
		"balancesAfter":  map[string]chainclient.Balances{"alice": story.aliceAfter, "bob": story.bobAfter, "keeper": story.keeperAfter},
	}
}
