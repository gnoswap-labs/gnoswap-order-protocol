package main

import (
	"fmt"
	"reflect"
	"strings"
)

type keeperRaceSnapshot struct {
	Order        *Order              `json:"order"`
	Balances     map[string]Balances `json:"balances"`
	FooAllowance int64               `json:"fooRouterAllowance"`
	BarAllowance int64               `json:"barRouterAllowance"`
}

type keeperRaceEvidence struct {
	beforeInterleave *keeperRaceSnapshot
	afterInterleave  *keeperRaceSnapshot
	beforeAttempt    *keeperRaceSnapshot
	afterFailure     *keeperRaceSnapshot
	interleaveTx     []TxResult
	rollbackExact    bool
}

func keeperRaceAssertTargetFirst(target, healthy Order) error {
	targetPriority, err := newPriorityOrder(target)
	if err != nil {
		return err
	}
	healthyPriority, err := newPriorityOrder(healthy)
	if err != nil {
		return err
	}
	if comparePriorityOrder(targetPriority, healthyPriority) >= 0 {
		return fmt.Errorf("race target must be ordered before the healthy peer")
	}
	return nil
}

func keeperRaceAssertExecutable(userNet, minimum int64) error {
	if userNet < minimum {
		return fmt.Errorf("target order is not executable before race: net=%d minimum=%d", userNet, minimum)
	}
	return nil
}

func keeperRaceAssertCaseResult(
	keeperErr error,
	rpc *keeperRaceRPC,
	evidence *keeperRaceEvidence,
	fills []Fill,
	expectedCode string,
	healthyOrderID uint64,
) (TxResult, error) {
	if keeperErr != nil {
		return TxResult{}, fmt.Errorf("run keeper pass: %w", keeperErr)
	}
	if rpc.hookErr != nil {
		return TxResult{}, fmt.Errorf("race observation: %w", rpc.hookErr)
	}
	if !rpc.triggered || !rpc.targetQuoteSeen {
		return TxResult{}, fmt.Errorf("keeper did not quote the target before its interleaving broadcast")
	}
	if len(rpc.failedReceipts) != 1 {
		return TxResult{}, fmt.Errorf("got %d failed committed keeper receipts, want exactly one", len(rpc.failedReceipts))
	}
	failed := rpc.failedReceipts[0]
	if !strings.Contains(failed.Log, expectedCode) {
		return TxResult{}, fmt.Errorf("stale keeper transaction returned log %q, want code %s", failed.Log, expectedCode)
	}
	if !evidence.rollbackExact {
		return TxResult{}, fmt.Errorf("failed keeper transaction did not preserve exact post-interleave balances and allowances")
	}
	if len(fills) != 1 || fills[0].OrderID != healthyOrderID {
		return TxResult{}, fmt.Errorf("race did not skip only the changed order and process its healthy peer in the same pass: %+v", fills)
	}
	if err := validFillReceipt(fills[0], true); err != nil {
		return TxResult{}, err
	}
	return failed, nil
}

func keeperRaceAssertUnauthorizedResult(
	keeperErr error,
	rpc *keeperRaceRPC,
	fills []Fill,
) error {
	if keeperErr == nil || !strings.Contains(keeperErr.Error(), "[GNOSWAP-ORDER-LIMIT-026]") {
		return fmt.Errorf("keeper did not propagate the committed unauthorized failure: err=%v fills=%+v", keeperErr, fills)
	}
	if rpc.hookErr != nil {
		return fmt.Errorf("observe unauthorized failure rollback: %w", rpc.hookErr)
	}
	if !rpc.triggered || len(rpc.failedReceipts) != 1 || !strings.Contains(rpc.failedReceipts[0].Log, "[GNOSWAP-ORDER-LIMIT-026]") {
		return fmt.Errorf("unauthorized attempt lacks a committed access-control failure receipt: %+v", rpc.failedReceipts)
	}
	if len(fills) != 0 {
		return fmt.Errorf("keeper returned fills after an unexpected unauthorized error: %+v", fills)
	}
	return nil
}

func keeperRaceSnapshotsEqual(before, after *keeperRaceSnapshot) bool {
	return reflect.DeepEqual(before, after)
}
