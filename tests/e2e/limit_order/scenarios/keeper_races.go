package scenarios

import (
	"context"
	"fmt"
	"strconv"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/chain"

	keeperrun "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/limit_order/internal/keeper"
)

func runKeeperRacesScenario(_ context.Context, h *scenarioHarness) (map[string]any, error) {
	// Given four target orders, each races one state-changing action after its real quote.
	cases := []struct {
		name         string
		targetTaking int64
		expectedCode string
		interleave   keeperRaceInterleave
	}{
		{
			name:         "cancel-after-quote",
			targetTaking: 200_000,
			expectedCode: "[GNOSWAP-ORDER-LIMIT-010]",
			interleave:   keeperRaceCancel,
		},
		{
			name:         "competing-partial-fill-after-quote",
			targetTaking: 200_000,
			expectedCode: "[GNOSWAP-ORDER-LIMIT-014]",
			interleave:   keeperRacePartialFill,
		},
		{
			name:         "competing-full-fill-after-quote",
			targetTaking: 200_000,
			expectedCode: "[GNOSWAP-ORDER-LIMIT-010]",
			interleave:   keeperRaceFullFill,
		},
		{
			name:         "price-move-after-quote",
			targetTaking: 700_000,
			expectedCode: "[GNOSWAP-ROUTER-001]",
			interleave:   keeperRaceMovePrice,
		},
	}

	caseReports := make([]map[string]any, 0, len(cases))
	for _, testCase := range cases {
		report, err := runKeeperRaceCase(h, testCase.name, testCase.targetTaking, testCase.expectedCode, testCase.interleave)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", testCase.name, err)
		}
		caseReports = append(caseReports, report)
	}

	// The fifth case is deliberately fatal: an ACL failure must escape the Keeper pass.
	unexpected, err := runKeeperRaceUnauthorized(h)
	if err != nil {
		return nil, fmt.Errorf("unexpected-error propagation: %w", err)
	}
	return map[string]any{
		"raceCases":           caseReports,
		"unexpectedErrorCase": unexpected,
	}, nil
}

func runKeeperRaceCase(
	h *scenarioHarness,
	name string,
	targetTaking int64,
	expectedCode string,
	interleave keeperRaceInterleave,
) (map[string]any, error) {
	// Given a target ahead of a healthy peer and an executable target quote.
	target, healthy, err := createKeeperRaceOrders(h, targetTaking)
	if err != nil {
		return nil, err
	}
	if err := keeperRaceAssertTargetFirst(target, healthy); err != nil {
		return nil, err
	}
	quote, userNet, err := h.quote(target, target.MakingAmount)
	if err != nil {
		return nil, fmt.Errorf("quote target order: %w", err)
	}
	minimum, err := keeperrun.MinimumNet(target, target.MakingAmount)
	if err != nil {
		return nil, err
	}
	if err := keeperRaceAssertExecutable(userNet, minimum); err != nil {
		return nil, err
	}

	// When the Keeper has quoted the target, commit the competing action before its stale broadcast.
	evidence := &keeperRaceEvidence{}
	fills, raceRPC, keeperErr := runKeeperRacePass(h, target.ID, func() error {
		if err := interleave(h, target, quote, evidence); err != nil {
			return err
		}
		evidence.afterInterleave, err = keeperRaceSnapshotFor(h, target.ID)
		if err != nil {
			return fmt.Errorf("snapshot state immediately before stale keeper broadcast: %w", err)
		}
		evidence.beforeAttempt = evidence.afterInterleave
		return nil
	}, func(receipt chainclient.TxResult) error {
		state, err := keeperRaceSnapshotFor(h, target.ID)
		if err != nil {
			return fmt.Errorf("snapshot state immediately after failed keeper broadcast: %w", err)
		}
		evidence.afterFailure = state
		evidence.rollbackExact = keeperRaceSnapshotsEqual(evidence.beforeAttempt, evidence.afterFailure)
		if !evidence.rollbackExact {
			return fmt.Errorf("failed keeper transaction changed order, balances, or Router allowances: before=%+v after=%+v", evidence.beforeAttempt, evidence.afterFailure)
		}
		if receipt.Success || receipt.TxHash == "" || receipt.Height <= 0 {
			return fmt.Errorf("race failure lacks a committed failed receipt: %+v", receipt)
		}
		return nil
	})

	// Then the stale target must roll back exactly while its healthy peer fills in that same pass.
	failed, err := keeperRaceAssertCaseResult(keeperErr, raceRPC, evidence, fills, expectedCode, healthy.ID)
	if err != nil {
		return nil, err
	}
	if err := keeperRaceCancelRemainder(h, target); err != nil {
		return nil, err
	}
	pending, err := h.pendingOrders()
	if err != nil {
		return nil, err
	}
	if len(pending) != 0 {
		return nil, fmt.Errorf("race subcase left pending orders: %+v", pending)
	}
	return map[string]any{
		"name":                 name,
		"targetOrder":          target,
		"healthyOrder":         healthy,
		"targetQuote":          quote,
		"expectedRaceCode":     expectedCode,
		"failedKeeperReceipt":  failed,
		"fillsInPass":          fills,
		"interleaveReceipts":   evidence.interleaveTx,
		"beforeInterleave":     evidence.beforeInterleave,
		"afterInterleave":      evidence.afterInterleave,
		"afterFailedBroadcast": evidence.afterFailure,
		"exactRollback":        evidence.rollbackExact,
	}, nil
}

func runKeeperRaceUnauthorized(h *scenarioHarness) (map[string]any, error) {
	// Given an executable Alice order that the Keeper is authorized to execute.
	approval, err := h.alice.Call(chainclient.BarPath, "Approve", h.info.LimitAddress, strconv.FormatInt(keeperRaceInput, 10))
	if err != nil {
		return nil, fmt.Errorf("approve unauthorized-case target input: %w", err)
	}
	h.transactions = append(h.transactions, approval)
	order, _, err := h.createOrder(h.alice, orderTerms{
		tokenIn:      h.info.BarPath,
		tokenOut:     h.info.FooPath,
		makingAmount: keeperRaceInput,
		takingAmount: 200_000,
		slippageBps:  0,
		expiresAt:    0,
	})
	if err != nil {
		return nil, err
	}
	quote, userNet, err := h.quote(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	minimum, err := keeperrun.MinimumNet(order, order.MakingAmount)
	if err != nil {
		return nil, err
	}
	if userNet < minimum {
		return nil, fmt.Errorf("unauthorized-case order is not executable: net=%d minimum=%d", userNet, minimum)
	}

	// When quoted, revoke the Adapter's keeper role before the real Keeper broadcast.
	var before, after *keeperRaceSnapshot
	fills, raceRPC, keeperErr := runKeeperRacePass(h, order.ID, func() error {
		var err error
		before, err = keeperRaceSnapshotFor(h, order.ID)
		if err != nil {
			return err
		}
		revoked, err := h.admin.Call(chainclient.KeeperPath, "RevokeRole", "2", h.info.AdapterAddress)
		if err != nil {
			return fmt.Errorf("revoke adapter keeper role after quote: %w", err)
		}
		h.transactions = append(h.transactions, revoked)
		return nil
	}, func(receipt chainclient.TxResult) error {
		var err error
		after, err = keeperRaceSnapshotFor(h, order.ID)
		if err != nil {
			return err
		}
		if !keeperRaceSnapshotsEqual(before, after) {
			return fmt.Errorf("unauthorized committed failure changed state: before=%+v after=%+v", before, after)
		}
		if receipt.Success || receipt.TxHash == "" || receipt.Height <= 0 {
			return fmt.Errorf("unauthorized attempt lacks committed failed receipt: %+v", receipt)
		}
		return nil
	})

	// Then ACL denial must be a committed error propagated by the pass, not a skipped-order result.
	if err := keeperRaceAssertUnauthorizedResult(keeperErr, raceRPC, fills); err != nil {
		return nil, err
	}
	granted, err := h.admin.Call(chainclient.KeeperPath, "GrantRole", "2", h.info.AdapterAddress)
	if err != nil {
		return nil, fmt.Errorf("restore adapter keeper role: %w", err)
	}
	h.transactions = append(h.transactions, granted)
	if err := keeperRaceCancelRemainder(h, order); err != nil {
		return nil, err
	}
	return map[string]any{
		"order":                 order,
		"quote":                 quote,
		"unexpectedKeeperError": keeperErr.Error(),
		"failedKeeperReceipt":   raceRPC.failedReceipts[0],
		"beforeAttempt":         before,
		"afterFailure":          after,
		"exactRollback":         keeperRaceSnapshotsEqual(before, after),
	}, nil
}
