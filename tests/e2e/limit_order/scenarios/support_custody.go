package scenarios

import (
	"fmt"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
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
	bob *chainclient.Chain

	aliceBefore  chainclient.Balances
	bobBefore    chainclient.Balances
	keeperBefore chainclient.Balances
	aliceAfter   chainclient.Balances
	bobAfter     chainclient.Balances
	keeperAfter  chainclient.Balances

	initial             custodySnapshot
	alicePartial        custodySnapshot
	bothOrders          custodySnapshot
	mixedOwnerPartials  custodySnapshot
	afterBobCancel      custodySnapshot
	afterResume         custodySnapshot
	completed           custodySnapshot
	afterNoOpKeeperPass custodySnapshot

	aliceOrder chainclient.Order
	bobOrder   chainclient.Order

	aliceCreationReceipt chainclient.TxResult
	bobApprovalReceipt   chainclient.TxResult
	bobCreationReceipt   chainclient.TxResult
	bobCancelReceipt     chainclient.TxResult
	protocolFeeHalt      chainclient.TxResult
	protocolFeeResume    chainclient.TxResult

	aliceFirstFill  keeperrun.Fill
	mixedBookFills  []keeperrun.Fill
	aliceMixedFill  keeperrun.Fill
	bobMixedFill    keeperrun.Fill
	postResumeFills []keeperrun.Fill

	aliceGrossOutput              int64
	aliceNetOutput                int64
	aliceExecutionFee             int64
	aliceBarExecutionFeeForwarded int64
}

func queryCustodySnapshot(chain *chainclient.Chain, alice, bob string, aliceOrderID, bobOrderID uint64) (custodySnapshot, error) {
	var snapshot custodySnapshot
	route := fmt.Sprintf("custody/%s/%s/%d/%d", alice, bob, aliceOrderID, bobOrderID)
	if err := chain.Query(route, &snapshot); err != nil {
		return custodySnapshot{}, fmt.Errorf("query shared custody snapshot: %w", err)
	}
	return snapshot, nil
}

func queryCustodyAllowance(chain *chainclient.Chain, token, owner, spender string) (int64, error) {
	var result struct {
		Allowance int64 `json:"allowance"`
	}
	if err := chain.Query(fmt.Sprintf("allowance/%s/%s/%s", token, owner, spender), &result); err != nil {
		return 0, fmt.Errorf("query %s allowance for %s to %s: %w", token, owner, spender, err)
	}
	return result.Allowance, nil
}

func custodyAccountBalances(chain *chainclient.Chain, address string) (chainclient.Balances, error) {
	var balances chainclient.Balances
	if err := chain.Query("balances/"+address, &balances); err != nil {
		return chainclient.Balances{}, fmt.Errorf("query token balances for %s: %w", address, err)
	}
	return balances, nil
}
