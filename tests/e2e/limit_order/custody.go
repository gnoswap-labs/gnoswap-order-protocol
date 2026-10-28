package main

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"strconv"
)

const (
	custodyOrderInput  int64  = 4_000_000
	custodyOrderOutput int64  = 2_000_000
	custodySlippageBps int64  = 1_000
	custodyFirstInput  uint64 = 1_000_000
	custodyMixedInput  uint64 = 500_000
)

type custodySnapshot struct {
	FooCustody              int64 `json:"fooCustody"`
	BarCustody              int64 `json:"barCustody"`
	FooPendingExecutionFee  int64 `json:"fooPendingExecutionFee"`
	BarPendingExecutionFee  int64 `json:"barPendingExecutionFee"`
	FooProtocolFeeDevOps    int64 `json:"fooProtocolFeeDevOps"`
	FooProtocolFeeGovStaker int64 `json:"fooProtocolFeeGovStaker"`
	BarProtocolFeeDevOps    int64 `json:"barProtocolFeeDevOps"`
	BarProtocolFeeGovStaker int64 `json:"barProtocolFeeGovStaker"`
	FooProtocolFeeBalance   int64 `json:"fooProtocolFeeBalance"`
	BarProtocolFeeBalance   int64 `json:"barProtocolFeeBalance"`
	GlobalIndexSize         int64 `json:"globalIndexSize"`
	OwnerIndexSize          int64 `json:"ownerIndexSize"`
	AliceGlobal             bool  `json:"aliceGlobal"`
	BobGlobal               bool  `json:"bobGlobal"`
	AliceOwner              bool  `json:"aliceOwner"`
	BobOwner                bool  `json:"bobOwner"`
	FooRouterAllowance      int64 `json:"fooRouterAllowance"`
	BarRouterAllowance      int64 `json:"barRouterAllowance"`
	FooProtocolFeeAllowance int64 `json:"fooProtocolFeeAllowance"`
	BarProtocolFeeAllowance int64 `json:"barProtocolFeeAllowance"`
	ProtocolFeeHalted       bool  `json:"protocolFeeHalted"`
}

func runSharedCustodyScenario(h *scenarioHarness) (map[string]any, error) {
	bob, err := newChain(h.remote, filepath.Join(h.state, "keys"), "bob")
	if err != nil {
		return nil, fmt.Errorf("open Bob signer: %w", err)
	}
	defer bob.Close()
	if bob.Address.String() != h.accounts.Bob {
		return nil, fmt.Errorf("Bob signer address %s does not match isolated account %s", bob.Address, h.accounts.Bob)
	}
	if err := bob.CheckChain(); err != nil {
		return nil, fmt.Errorf("check Bob signer chain: %w", err)
	}
	if h.info.ExecutionFeeRate <= 0 || h.info.ExecutionFeeRate > 1_000 {
		return nil, fmt.Errorf("shared custody scenario requires a positive configured execution fee rate, got %d bps", h.info.ExecutionFeeRate)
	}
	// Isolate Limit execution fees from Router's independently deferred fee ledger.
	// Pool swap fees and the real Router execution remain enabled.
	routerConfig, err := h.admin.Call("gno.land/r/gnoswap/router", "SetSwapFee", "0")
	if err != nil {
		return nil, fmt.Errorf("isolate Limit fee accounting: %w", err)
	}
	h.transactions = append(h.transactions, routerConfig)

	balancesBefore, err := h.balances()
	if err != nil {
		return nil, err
	}
	bobBefore, err := custodyAccountBalances(h.admin, bob.Address.String())
	if err != nil {
		return nil, err
	}
	keeperBefore := balancesBefore["keeper"]
	aliceBefore := balancesBefore["alice"]
	initial, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, 1, 2)
	if err != nil {
		return nil, err
	}
	if initial.ProtocolFeeHalted || initial.GlobalIndexSize != 0 || initial.OwnerIndexSize != 0 ||
		initial.FooPendingExecutionFee != 0 || initial.BarPendingExecutionFee != 0 || initial.FooCustody != 0 || initial.BarCustody != 0 {
		return nil, fmt.Errorf("shared custody scenario requires empty initial custody and indexes: %+v", initial)
	}
	if err := custodyNoTransientAllowances(initial); err != nil {
		return nil, err
	}
	if bobBefore.Bar < custodyOrderInput {
		return nil, fmt.Errorf("Bob is not funded with enough BAR for his order: balance=%d required=%d", bobBefore.Bar, custodyOrderInput)
	}

	haltReceipt, err := h.admin.Call("gno.land/r/gnoswap/halt/v1", "SetOperationStatus", "protocol_fee", "true")
	if err != nil {
		return nil, fmt.Errorf("halt protocol-fee collection: %w", err)
	}
	if err := validReceipt(haltReceipt); err != nil {
		return nil, err
	}
	h.transactions = append(h.transactions, haltReceipt)
	halted, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, 1, 2)
	if err != nil {
		return nil, err
	}
	if !halted.ProtocolFeeHalted {
		return nil, fmt.Errorf("protocol-fee collection did not enter the halted state: %+v", halted)
	}

	aliceOrder, aliceCreate, err := h.createOrder(
		h.alice, h.info.FooPath, h.info.BarPath,
		custodyOrderInput, custodyOrderOutput, custodySlippageBps, 0,
	)
	if err != nil {
		return nil, fmt.Errorf("create Alice FOO-to-BAR order: %w", err)
	}
	if err := requireCustodyOrderCreated(aliceCreate, aliceOrder); err != nil {
		return nil, err
	}
	aliceOnly, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, 2)
	if err != nil {
		return nil, err
	}
	if err := custodyNoTransientAllowances(aliceOnly); err != nil {
		return nil, err
	}
	if err := custodyAssertIndexes(aliceOnly, 1, 1, true, false); err != nil {
		return nil, err
	}
	aliceActive, err := h.admin.QueryOrder(aliceOrder.ID)
	if err != nil {
		return nil, err
	}
	if err := assertCustodyBalanceEquation(initial, aliceOnly, aliceActive, nil); err != nil {
		return nil, err
	}

	aliceFirstFills, err := h.keeperPass(custodyFirstInput)
	if err != nil {
		return nil, fmt.Errorf("Keeper's first Alice partial pass: %w", err)
	}
	if len(aliceFirstFills) != 1 || aliceFirstFills[0].OrderID != aliceOrder.ID {
		return nil, fmt.Errorf("first Keeper pass must partially fill only Alice's order: %+v", aliceFirstFills)
	}
	aliceFirstFill := aliceFirstFills[0]
	if aliceFirstFill.SelectedInput <= 0 || aliceFirstFill.SelectedInput >= aliceOrder.MakingAmount {
		return nil, fmt.Errorf("Alice's first Keeper fill was not partial: %+v", aliceFirstFill)
	}
	if err := requireDeferredCustodyFill(aliceFirstFill, aliceOrder, initial.BarPendingExecutionFee, initial.BarPendingExecutionFee+aliceFirstFill.ExpectedExecutionFee); err != nil {
		return nil, err
	}
	aliceAfterFirst, err := h.admin.QueryOrder(aliceOrder.ID)
	if err != nil {
		return nil, err
	}
	if aliceAfterFirst == nil || aliceAfterFirst.Status != "PARTIALLY_FILLED" ||
		aliceAfterFirst.FilledInput != aliceFirstFill.SelectedInput ||
		aliceAfterFirst.RemainingInput != aliceOrder.MakingAmount-aliceFirstFill.SelectedInput ||
		aliceAfterFirst.GrossOutput != aliceFirstFill.QuotedOut ||
		aliceAfterFirst.ExecutionFee != aliceFirstFill.ExpectedCumulativeExecutionFee {
		return nil, fmt.Errorf("Alice's deferred partial order state is inconsistent with the committed Keeper fill: %+v", aliceAfterFirst)
	}
	aliceFirstState, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, 2)
	if err != nil {
		return nil, err
	}
	if !aliceFirstState.ProtocolFeeHalted || aliceFirstState.BarPendingExecutionFee <= 0 || aliceFirstState.FooPendingExecutionFee != 0 {
		return nil, fmt.Errorf("halted Alice fill did not create pending BAR execution fees only: %+v", aliceFirstState)
	}
	if err := custodyNoTransientAllowances(aliceFirstState); err != nil {
		return nil, err
	}
	if err := custodyAssertIndexes(aliceFirstState, 1, 1, true, false); err != nil {
		return nil, err
	}
	if err := assertCustodyBalanceEquation(initial, aliceFirstState, aliceAfterFirst, nil); err != nil {
		return nil, err
	}
	if err := custodyAssertNoProtocolFeeTransfer(aliceFirstState, initial, "Alice's halted partial fill"); err != nil {
		return nil, err
	}
	aliceAfterFirstBalances, err := h.balances()
	if err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice FOO after first partial", aliceBefore.Foo, aliceAfterFirstBalances["alice"].Foo, -custodyOrderInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice BAR after first partial", aliceBefore.Bar, aliceAfterFirstBalances["alice"].Bar, aliceFirstFill.ExpectedUserNet); err != nil {
		return nil, err
	}
	bobAfterFirst, err := custodyAccountBalances(h.admin, bob.Address.String())
	if err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob BAR during Alice's first partial fill", bobBefore.Bar, bobAfterFirst.Bar, 0); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob FOO during Alice's first partial fill", bobBefore.Foo, bobAfterFirst.Foo, 0); err != nil {
		return nil, err
	}
	if err := custodyAssertKeeperUnchanged(h, keeperBefore); err != nil {
		return nil, err
	}

	bobApproval, err := bob.Call(barPath, "Approve", h.info.Escrow, strconv.FormatInt(custodyOrderInput, 10))
	if err != nil {
		return nil, fmt.Errorf("approve Bob's BAR principal for Limit custody: %w", err)
	}
	if err := validReceipt(bobApproval); err != nil {
		return nil, err
	}
	h.transactions = append(h.transactions, bobApproval)
	bobAllowance, err := queryCustodyAllowance(h.admin, "bar", bob.Address.String(), h.info.Escrow)
	if err != nil {
		return nil, err
	}
	if bobAllowance != custodyOrderInput {
		return nil, fmt.Errorf("Bob's committed BAR approval is %d, expected %d", bobAllowance, custodyOrderInput)
	}
	bobOrder, bobCreate, err := h.createOrder(
		bob, h.info.BarPath, h.info.FooPath,
		custodyOrderInput, custodyOrderOutput, custodySlippageBps, 0,
	)
	if err != nil {
		return nil, fmt.Errorf("create Bob BAR-to-FOO order: %w", err)
	}
	if err := requireCustodyOrderCreated(bobCreate, bobOrder); err != nil {
		return nil, err
	}
	bobAllowance, err = queryCustodyAllowance(h.admin, "bar", bob.Address.String(), h.info.Escrow)
	if err != nil {
		return nil, err
	}
	if bobAllowance != 0 {
		return nil, fmt.Errorf("Bob's exact BAR approval was not consumed by his principal deposit: remaining allowance=%d", bobAllowance)
	}
	bothOrders, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if bothOrders.BarPendingExecutionFee != aliceFirstState.BarPendingExecutionFee || bothOrders.FooPendingExecutionFee != 0 {
		return nil, fmt.Errorf("Bob's BAR principal changed Alice's pending BAR execution fee: before=%+v after=%+v", aliceFirstState, bothOrders)
	}
	if err := custodyNoTransientAllowances(bothOrders); err != nil {
		return nil, err
	}
	if err := custodyAssertIndexes(bothOrders, 2, 2, true, true); err != nil {
		return nil, err
	}
	aliceActive, err = h.admin.QueryOrder(aliceOrder.ID)
	if err != nil {
		return nil, err
	}
	bobActive, err := h.admin.QueryOrder(bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if err := assertCustodyBalanceEquation(initial, bothOrders, aliceActive, bobActive); err != nil {
		return nil, err
	}
	bothBalances, err := h.balances()
	if err != nil {
		return nil, err
	}
	bobAfterDeposit, err := custodyAccountBalances(h.admin, bob.Address.String())
	if err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice FOO while Bob deposits BAR", aliceBefore.Foo, bothBalances["alice"].Foo, -custodyOrderInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice BAR while Bob deposits BAR", aliceBefore.Bar, bothBalances["alice"].Bar, aliceFirstFill.ExpectedUserNet); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob BAR principal deposit", bobBefore.Bar, bobAfterDeposit.Bar, -custodyOrderInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob FOO before execution", bobBefore.Foo, bobAfterDeposit.Foo, 0); err != nil {
		return nil, err
	}
	if err := custodyAssertKeeperUnchanged(h, keeperBefore); err != nil {
		return nil, err
	}

	mixedFills, err := h.keeperPass(custodyMixedInput)
	if err != nil {
		return nil, fmt.Errorf("Keeper mixed-owner partial pass: %w", err)
	}
	if len(mixedFills) != 2 {
		return nil, fmt.Errorf("mixed-owner Keeper pass must process both eligible reverse-direction orders, got %+v", mixedFills)
	}
	ordersByID := map[uint64]Order{aliceOrder.ID: aliceOrder, bobOrder.ID: bobOrder}
	pendingExecutionFeeByToken := map[string]int64{
		h.info.FooPath: bothOrders.FooPendingExecutionFee,
		h.info.BarPath: bothOrders.BarPendingExecutionFee,
	}
	fillsByID := make(map[uint64]Fill, len(mixedFills))
	for _, fill := range mixedFills {
		order, exists := ordersByID[fill.OrderID]
		if !exists {
			return nil, fmt.Errorf("mixed-owner Keeper pass filled unexpected order %d", fill.OrderID)
		}
		if _, duplicate := fillsByID[fill.OrderID]; duplicate {
			return nil, fmt.Errorf("mixed-owner Keeper pass filled order %d more than once", fill.OrderID)
		}
		if fill.SelectedInput <= 0 || fill.SelectedInput >= order.RemainingInput {
			return nil, fmt.Errorf("mixed-owner Keeper fill was not partial for order %d: %+v", fill.OrderID, fill)
		}
		executionFeeBefore := pendingExecutionFeeByToken[order.TokenOut]
		if err := requireDeferredCustodyFill(fill, order, executionFeeBefore, executionFeeBefore+fill.ExpectedExecutionFee); err != nil {
			return nil, err
		}
		pendingExecutionFeeByToken[order.TokenOut] = executionFeeBefore + fill.ExpectedExecutionFee
		fillsByID[fill.OrderID] = fill
	}
	aliceMixedFill, aliceFilled := fillsByID[aliceOrder.ID]
	bobMixedFill, bobFilled := fillsByID[bobOrder.ID]
	if !aliceFilled || !bobFilled {
		return nil, fmt.Errorf("mixed-owner Keeper pass did not execute both directions: %+v", fillsByID)
	}
	if aliceMixedFill.ExpectedExecutionFee <= 0 || bobMixedFill.ExpectedExecutionFee <= 0 {
		return nil, fmt.Errorf("both token directions must accrue positive deferred execution fees: Alice=%+v Bob=%+v", aliceMixedFill, bobMixedFill)
	}
	aliceActive, err = h.admin.QueryOrder(aliceOrder.ID)
	if err != nil {
		return nil, err
	}
	bobActive, err = h.admin.QueryOrder(bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if aliceActive == nil || bobActive == nil || aliceActive.RemainingInput <= 0 || bobActive.RemainingInput <= 0 {
		return nil, fmt.Errorf("Keeper partial fills must leave both principals open for subsequent isolation checks: Alice=%+v Bob=%+v", aliceActive, bobActive)
	}
	mixedState, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if mixedState.BarPendingExecutionFee != bothOrders.BarPendingExecutionFee+aliceMixedFill.ExpectedExecutionFee ||
		mixedState.FooPendingExecutionFee != bobMixedFill.ExpectedExecutionFee || !mixedState.ProtocolFeeHalted {
		return nil, fmt.Errorf("mixed-owner deferred execution fees do not reconcile by output token: %+v", mixedState)
	}
	if err := custodyNoTransientAllowances(mixedState); err != nil {
		return nil, err
	}
	if err := custodyAssertIndexes(mixedState, 2, 2, true, true); err != nil {
		return nil, err
	}
	if err := assertCustodyBalanceEquation(initial, mixedState, aliceActive, bobActive); err != nil {
		return nil, err
	}
	if err := custodyAssertNoProtocolFeeTransfer(mixedState, initial, "mixed-owner halted partial fills"); err != nil {
		return nil, err
	}
	mixedBalances, err := h.balances()
	if err != nil {
		return nil, err
	}
	bobAfterMixed, err := custodyAccountBalances(h.admin, bob.Address.String())
	if err != nil {
		return nil, err
	}
	aliceNetBeforeCancel := aliceFirstFill.ExpectedUserNet + aliceMixedFill.ExpectedUserNet
	if err := custodyRequireDelta("Alice FOO after mixed Keeper pass", aliceBefore.Foo, mixedBalances["alice"].Foo, -custodyOrderInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice BAR after mixed Keeper pass", aliceBefore.Bar, mixedBalances["alice"].Bar, aliceNetBeforeCancel); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob BAR before partial-order cancel", bobBefore.Bar, bobAfterMixed.Bar, -custodyOrderInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob FOO after reverse-direction Keeper fill", bobBefore.Foo, bobAfterMixed.Foo, bobMixedFill.ExpectedUserNet); err != nil {
		return nil, err
	}
	if err := custodyAssertKeeperUnchanged(h, keeperBefore); err != nil {
		return nil, err
	}

	cancelRefund := bobActive.RemainingInput
	cancelReceipt, err := bob.Call(orderPath, "CancelOrder", strconv.FormatUint(bobOrder.ID, 10))
	if err != nil {
		return nil, fmt.Errorf("cancel Bob's partially filled remainder: %w", err)
	}
	if err := requireCustodyEvent(cancelReceipt, "LimitOrderCancelled", eventAttribute{Key: "orderId", Value: strconv.FormatUint(bobOrder.ID, 10)},
		eventAttribute{Key: "refundIn", Value: strconv.FormatInt(cancelRefund, 10)}); err != nil {
		return nil, err
	}
	if cancelReceipt.hasEvent("LimitExecutionFeeCollected") {
		return nil, fmt.Errorf("Bob's principal refund unexpectedly collected execution fees: %+v", cancelReceipt)
	}
	h.transactions = append(h.transactions, cancelReceipt)
	bobTerminal, err := h.admin.QueryOrder(bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if bobTerminal != nil {
		return nil, fmt.Errorf("partially filled and cancelled Bob order remains queryable: %+v", bobTerminal)
	}
	bobCancelledState, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if bobCancelledState.FooPendingExecutionFee != mixedState.FooPendingExecutionFee || bobCancelledState.BarPendingExecutionFee != mixedState.BarPendingExecutionFee {
		return nil, fmt.Errorf("Bob's cancellation changed either owner's pending execution fees: before=%+v after=%+v", mixedState, bobCancelledState)
	}
	if err := custodyNoTransientAllowances(bobCancelledState); err != nil {
		return nil, err
	}
	if err := custodyAssertIndexes(bobCancelledState, 1, 1, true, false); err != nil {
		return nil, err
	}
	aliceActive, err = h.admin.QueryOrder(aliceOrder.ID)
	if err != nil {
		return nil, err
	}
	if aliceActive == nil || aliceActive.RemainingInput != custodyOrderInput-aliceFirstFill.SelectedInput-aliceMixedFill.SelectedInput {
		return nil, fmt.Errorf("Bob's cancellation changed Alice's remaining FOO principal: %+v", aliceActive)
	}
	if err := assertCustodyBalanceEquation(initial, bobCancelledState, aliceActive, nil); err != nil {
		return nil, err
	}
	if err := custodyAssertNoProtocolFeeTransfer(bobCancelledState, initial, "Bob's partial remainder cancellation"); err != nil {
		return nil, err
	}
	bobAfterCancel, err := custodyAccountBalances(h.admin, bob.Address.String())
	if err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob BAR after partial remainder refund", bobBefore.Bar, bobAfterCancel.Bar, -bobMixedFill.SelectedInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob FOO after partial remainder refund", bobBefore.Foo, bobAfterCancel.Foo, bobMixedFill.ExpectedUserNet); err != nil {
		return nil, err
	}
	aliceAfterBobCancel, err := h.balances()
	if err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice FOO after Bob cancellation", aliceBefore.Foo, aliceAfterBobCancel["alice"].Foo, -custodyOrderInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice BAR after Bob cancellation", aliceBefore.Bar, aliceAfterBobCancel["alice"].Bar, aliceNetBeforeCancel); err != nil {
		return nil, err
	}
	if err := custodyAssertKeeperUnchanged(h, keeperBefore); err != nil {
		return nil, err
	}

	resumeReceipt, err := h.admin.Call("gno.land/r/gnoswap/halt/v1", "SetOperationStatus", "protocol_fee", "false")
	if err != nil {
		return nil, fmt.Errorf("resume protocol-fee collection: %w", err)
	}
	if err := validReceipt(resumeReceipt); err != nil {
		return nil, err
	}
	h.transactions = append(h.transactions, resumeReceipt)
	resumed, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if resumed.ProtocolFeeHalted || resumed.FooPendingExecutionFee != bobCancelledState.FooPendingExecutionFee || resumed.BarPendingExecutionFee != bobCancelledState.BarPendingExecutionFee {
		return nil, fmt.Errorf("resuming collection changed pending execution fee balances or did not clear the halt: before=%+v after=%+v", bobCancelledState, resumed)
	}
	if err := custodyNoTransientAllowances(resumed); err != nil {
		return nil, err
	}
	if err := custodyAssertIndexes(resumed, 1, 1, true, false); err != nil {
		return nil, err
	}
	if err := assertCustodyBalanceEquation(initial, resumed, aliceActive, nil); err != nil {
		return nil, err
	}
	if err := custodyAssertNoProtocolFeeTransfer(resumed, initial, "collection resumed before the next fill"); err != nil {
		return nil, err
	}

	postResumeFills := make([]Fill, 0, 2)
	stateBeforeResumeFills := resumed
	aliceNetOutput := aliceNetBeforeCancel
	aliceGrossOutput := aliceFirstFill.QuotedOut + aliceMixedFill.QuotedOut
	aliceExecutionFeeTotal := aliceFirstFill.ExpectedExecutionFee + aliceMixedFill.ExpectedExecutionFee
	forwardedAfterResume := int64(0)
	completed := false
	for pass := range 8 {
		fills, err := h.keeperPass(0)
		if err != nil {
			return nil, fmt.Errorf("Keeper resumed Alice completion pass %d: %w", pass+1, err)
		}
		if len(fills) == 0 {
			return nil, fmt.Errorf("Keeper made no progress on Alice's resumed order at pass %d", pass+1)
		}
		for _, fill := range fills {
			if fill.OrderID != aliceOrder.ID {
				return nil, fmt.Errorf("resumed Keeper pass filled unexpected order %d", fill.OrderID)
			}
			orderAfterFill, err := h.admin.QueryOrder(aliceOrder.ID)
			if err != nil {
				return nil, err
			}
			stateBeforeForward := stateBeforeResumeFills
			forwarded := stateBeforeForward.BarPendingExecutionFee + fill.ExpectedExecutionFee
			if err := requireCollectedCustodyFill(fill, aliceOrder, forwarded, orderAfterFill == nil); err != nil {
				return nil, err
			}
			if forwarded > 0 {
				forwardedAfterResume += forwarded
			}
			postResumeFills = append(postResumeFills, fill)
			aliceNetOutput += fill.ExpectedUserNet
			aliceGrossOutput += fill.QuotedOut
			aliceExecutionFeeTotal += fill.ExpectedExecutionFee

			next, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, bobOrder.ID)
			if err != nil {
				return nil, err
			}
			if next.ProtocolFeeHalted || next.BarPendingExecutionFee != 0 || next.FooPendingExecutionFee != resumed.FooPendingExecutionFee {
				return nil, fmt.Errorf("resumed fill did not flush only BAR pending execution fees: %+v", next)
			}
			if err := custodyNoTransientAllowances(next); err != nil {
				return nil, err
			}
			if orderAfterFill == nil {
				if err := custodyAssertIndexes(next, 0, 0, false, false); err != nil {
					return nil, err
				}
				completed = true
			} else if err := custodyAssertIndexes(next, 1, 1, true, false); err != nil {
				return nil, err
			}
			if err := assertCustodyBalanceEquation(initial, next, orderAfterFill, nil); err != nil {
				return nil, err
			}
			if err := custodyAssertForwardedFeeDelta(stateBeforeForward, next, forwarded); err != nil {
				return nil, err
			}
			stateBeforeResumeFills = next
			if completed {
				break
			}
		}
		if completed {
			break
		}
	}
	if !completed || len(postResumeFills) == 0 {
		return nil, fmt.Errorf("Keeper did not complete Alice's order after protocol-fee collection resumed: fills=%+v", postResumeFills)
	}
	if bobMixedFill.ExpectedExecutionFee <= 0 || resumed.BarPendingExecutionFee <= 0 || forwardedAfterResume < resumed.BarPendingExecutionFee {
		return nil, fmt.Errorf("Alice's deferred BAR execution fee was not forwarded on a resumed fill: pending=%d forwarded=%d Bob execution fee=%d", resumed.BarPendingExecutionFee, forwardedAfterResume, bobMixedFill.ExpectedExecutionFee)
	}
	finalState := stateBeforeResumeFills
	if finalState.BarPendingExecutionFee != 0 || finalState.FooPendingExecutionFee != bobMixedFill.ExpectedExecutionFee {
		return nil, fmt.Errorf("final shared custody retained the wrong token execution fee buckets: %+v", finalState)
	}
	if err := custodyAssertIndexes(finalState, 0, 0, false, false); err != nil {
		return nil, err
	}
	if err := custodyAssertForwardedFeeDelta(initial, finalState, aliceExecutionFeeTotal); err != nil {
		return nil, err
	}
	if err := custodyAssertKeeperUnchanged(h, keeperBefore); err != nil {
		return nil, err
	}
	aliceAfter, err := h.balances()
	if err != nil {
		return nil, err
	}
	bobAfter, err := custodyAccountBalances(h.admin, bob.Address.String())
	if err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice final FOO input", aliceBefore.Foo, aliceAfter["alice"].Foo, -custodyOrderInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Alice final BAR net output", aliceBefore.Bar, aliceAfter["alice"].Bar, aliceNetOutput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob final BAR input", bobBefore.Bar, bobAfter.Bar, -bobMixedFill.SelectedInput); err != nil {
		return nil, err
	}
	if err := custodyRequireDelta("Bob final FOO net output", bobBefore.Foo, bobAfter.Foo, bobMixedFill.ExpectedUserNet); err != nil {
		return nil, err
	}
	aliceTerminal, err := h.admin.QueryOrder(aliceOrder.ID)
	if err != nil {
		return nil, err
	}
	if aliceTerminal != nil {
		return nil, fmt.Errorf("completed Alice order remains queryable: %+v", aliceTerminal)
	}

	noOpFills, err := h.keeperPass(0)
	if err != nil {
		return nil, fmt.Errorf("verify no duplicate fee flush with an empty Keeper pass: %w", err)
	}
	if len(noOpFills) != 0 {
		return nil, fmt.Errorf("empty post-completion Keeper pass produced fills: %+v", noOpFills)
	}
	afterNoOp, err := queryCustodySnapshot(h.admin, h.accounts.Alice, h.accounts.Bob, aliceOrder.ID, bobOrder.ID)
	if err != nil {
		return nil, err
	}
	if afterNoOp != finalState {
		return nil, fmt.Errorf("empty Keeper pass changed shared custody or protocol-fee accounting: before=%+v after=%+v", finalState, afterNoOp)
	}
	if err := custodyAssertKeeperUnchanged(h, keeperBefore); err != nil {
		return nil, err
	}
	keeperAfter, err := custodyAccountBalances(h.admin, h.accounts.Keeper)
	if err != nil {
		return nil, err
	}
	if keeperAfter != keeperBefore {
		return nil, fmt.Errorf("Keeper token balances changed despite no fee or principal entitlement: before=%+v after=%+v", keeperBefore, keeperAfter)
	}

	return map[string]any{
		"aliceAddress":                  h.accounts.Alice,
		"bobAddress":                    h.accounts.Bob,
		"aliceOrder":                    aliceOrder,
		"bobOrder":                      bobOrder,
		"aliceCreationReceipt":          aliceCreate,
		"bobApprovalReceipt":            bobApproval,
		"bobCreationReceipt":            bobCreate,
		"aliceFirstFill":                aliceFirstFill,
		"mixedBookFills":                mixedFills,
		"bobCancelReceipt":              cancelReceipt,
		"protocolFeeHaltReceipt":        haltReceipt,
		"protocolFeeResumeReceipt":      resumeReceipt,
		"postResumeFills":               postResumeFills,
		"aliceGrossOutput":              aliceGrossOutput,
		"aliceNetOutput":                aliceNetOutput,
		"bobNetOutput":                  bobMixedFill.ExpectedUserNet,
		"aliceExecutionFee":             aliceExecutionFeeTotal,
		"aliceBarExecutionFeeForwarded": forwardedAfterResume,
		"bobPendingFooExecutionFee":     finalState.FooPendingExecutionFee,
		"explicitDonations":             Balances{},
		"states": map[string]custodySnapshot{
			"initial": initial, "alicePartial": aliceFirstState, "bothOrders": bothOrders,
			"mixedOwnerPartials": mixedState, "afterBobCancel": bobCancelledState,
			"afterResume": resumed, "completed": finalState, "afterNoOpKeeperPass": afterNoOp,
		},
		"balancesBefore": map[string]Balances{"alice": aliceBefore, "bob": bobBefore, "keeper": keeperBefore},
		"balancesAfter":  map[string]Balances{"alice": aliceAfter["alice"], "bob": bobAfter, "keeper": keeperAfter},
	}, nil
}

func queryCustodySnapshot(chain *Chain, alice, bob string, aliceOrderID, bobOrderID uint64) (custodySnapshot, error) {
	var snapshot custodySnapshot
	route := fmt.Sprintf("custody/%s/%s/%d/%d", alice, bob, aliceOrderID, bobOrderID)
	if err := chain.Query(route, &snapshot); err != nil {
		return custodySnapshot{}, fmt.Errorf("query shared custody snapshot: %w", err)
	}
	return snapshot, nil
}

func queryCustodyAllowance(chain *Chain, token, owner, spender string) (int64, error) {
	var result struct {
		Allowance int64 `json:"allowance"`
	}
	if err := chain.Query(fmt.Sprintf("allowance/%s/%s/%s", token, owner, spender), &result); err != nil {
		return 0, fmt.Errorf("query %s allowance for %s to %s: %w", token, owner, spender, err)
	}
	return result.Allowance, nil
}

func custodyAccountBalances(chain *Chain, address string) (Balances, error) {
	var balances Balances
	if err := chain.Query("balances/"+address, &balances); err != nil {
		return Balances{}, fmt.Errorf("query token balances for %s: %w", address, err)
	}
	return balances, nil
}

func requireCustodyOrderCreated(receipt TxResult, order Order) error {
	return requireCustodyEvent(receipt, "LimitOrderCreated",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(order.ID, 10)},
		eventAttribute{Key: "owner", Value: order.Owner},
		eventAttribute{Key: "executionFeeRate", Value: strconv.FormatInt(order.ExecutionFeeRate, 10)},
	)
}

func custodyRequireOrderQuote(fill Fill, order Order) error {
	expectedRoute := order.TokenIn + ":" + order.TokenOut + ":500"
	if fill.RouteArr != expectedRoute || fill.QuoteArr != "100" {
		return fmt.Errorf("Keeper fill for order %d did not use its real direction-specific route and quote: route=%q quote=%q expectedRoute=%q expectedQuote=%q",
			fill.OrderID, fill.RouteArr, fill.QuoteArr, expectedRoute, "100")
	}
	return nil
}

func requireDeferredCustodyFill(fill Fill, order Order, pendingBefore, pendingAfter int64) error {
	if err := validReceipt(fill.Receipt); err != nil {
		return fmt.Errorf("deferred fill %d: %w", fill.OrderID, err)
	}
	if fill.OrderID != order.ID || fill.ExpectedExecutionFee <= 0 || fill.SelectedInput <= 0 || fill.QuotedOut <= 0 || fill.ExpectedUserNet <= 0 {
		return fmt.Errorf("deferred fill has invalid amounts or order identity: fill=%+v order=%+v", fill, order)
	}
	if err := custodyRequireOrderQuote(fill, order); err != nil {
		return err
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
		return fmt.Errorf("deferred fill %d receipt does not match its route and amounts: %+v", fill.OrderID, fill.Receipt)
	}
	if err := requireCustodyEvent(fill.Receipt, "LimitOrderFilled", eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}); err != nil {
		return err
	}
	if pendingAfter != pendingBefore+fill.ExpectedExecutionFee {
		return fmt.Errorf("deferred fill %d pending-execution-fee arithmetic mismatch: before=%d executionFee=%d after=%d", fill.OrderID, pendingBefore, fill.ExpectedExecutionFee, pendingAfter)
	}
	if err := requireCustodyEvent(fill.Receipt, "LimitExecutionFeeCollected",
		eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
		eventAttribute{Key: "tokenPath", Value: order.TokenOut},
		eventAttribute{Key: "executionFeeAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
		eventAttribute{Key: "forwardedAmount", Value: "0"},
		eventAttribute{Key: "pendingAmount", Value: strconv.FormatInt(pendingAfter, 10)},
	); err != nil {
		return err
	}
	if fill.Receipt.hasEvent("LimitOrderCompleted", eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}) {
		return fmt.Errorf("deferred partial fill %d unexpectedly completed the order", fill.OrderID)
	}
	return nil
}

func requireCollectedCustodyFill(fill Fill, order Order, forwarded int64, mustComplete bool) error {
	if err := validReceipt(fill.Receipt); err != nil {
		return fmt.Errorf("collected fill %d: %w", fill.OrderID, err)
	}
	if fill.OrderID != order.ID || fill.SelectedInput <= 0 || fill.QuotedOut <= 0 || fill.ExpectedUserNet <= 0 || fill.ExpectedExecutionFee < 0 {
		return fmt.Errorf("collected fill has invalid amounts or order identity: fill=%+v order=%+v", fill, order)
	}
	if err := custodyRequireOrderQuote(fill, order); err != nil {
		return err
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
		return fmt.Errorf("collected fill %d receipt does not match its route and amounts: %+v", fill.OrderID, fill.Receipt)
	}
	if err := requireCustodyEvent(fill.Receipt, "LimitOrderFilled", eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}); err != nil {
		return err
	}
	if forwarded > 0 {
		if err := requireCustodyEvent(fill.Receipt, "LimitExecutionFeeCollected",
			eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
			eventAttribute{Key: "tokenPath", Value: order.TokenOut},
			eventAttribute{Key: "executionFeeAmount", Value: strconv.FormatInt(fill.ExpectedExecutionFee, 10)},
			eventAttribute{Key: "forwardedAmount", Value: strconv.FormatInt(forwarded, 10)},
			eventAttribute{Key: "pendingAmount", Value: "0"},
		); err != nil {
			return err
		}
	} else if fill.Receipt.hasEvent("LimitExecutionFeeCollected", eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}) {
		return fmt.Errorf("zero-fee resumed fill %d emitted an unexpected execution-fee collection event", fill.OrderID)
	}
	if mustComplete {
		if err := requireCustodyEvent(fill.Receipt, "LimitOrderCompleted",
			eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)},
			eventAttribute{Key: "cumulativeExecutionFee", Value: strconv.FormatInt(fill.ExpectedCumulativeExecutionFee, 10)}); err != nil {
			return err
		}
	} else if fill.Receipt.hasEvent("LimitOrderCompleted", eventAttribute{Key: "orderId", Value: strconv.FormatUint(fill.OrderID, 10)}) {
		return fmt.Errorf("nonterminal resumed fill %d unexpectedly completed the order", fill.OrderID)
	}
	return nil
}

func requireCustodyEvent(receipt TxResult, eventType string, identity eventAttribute, expected ...eventAttribute) error {
	if err := validReceipt(receipt); err != nil {
		return err
	}
	var events []receiptEvent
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
	if count != 1 || !receipt.hasEvent(eventType, expected...) {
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

func assertCustodyBalanceEquation(initial, current custodySnapshot, alice, bob *Order) error {
	fooPrincipal, barPrincipal := int64(0), int64(0)
	for _, order := range []*Order{alice, bob} {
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

func custodyAssertKeeperUnchanged(h *scenarioHarness, before Balances) error {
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
