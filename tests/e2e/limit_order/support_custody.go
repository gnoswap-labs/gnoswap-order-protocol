package main

import (
	"fmt"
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

type sharedCustodyStory struct {
	h   *scenarioHarness
	bob *Chain

	aliceBefore  Balances
	bobBefore    Balances
	keeperBefore Balances
	aliceAfter   Balances
	bobAfter     Balances
	keeperAfter  Balances

	initial             custodySnapshot
	alicePartial        custodySnapshot
	bothOrders          custodySnapshot
	mixedOwnerPartials  custodySnapshot
	afterBobCancel      custodySnapshot
	afterResume         custodySnapshot
	completed           custodySnapshot
	afterNoOpKeeperPass custodySnapshot

	aliceOrder Order
	bobOrder   Order

	aliceCreationReceipt TxResult
	bobApprovalReceipt   TxResult
	bobCreationReceipt   TxResult
	bobCancelReceipt     TxResult
	protocolFeeHalt      TxResult
	protocolFeeResume    TxResult

	aliceFirstFill  Fill
	mixedBookFills  []Fill
	aliceMixedFill  Fill
	bobMixedFill    Fill
	postResumeFills []Fill

	aliceGrossOutput              int64
	aliceNetOutput                int64
	aliceExecutionFee             int64
	aliceBarExecutionFeeForwarded int64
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
