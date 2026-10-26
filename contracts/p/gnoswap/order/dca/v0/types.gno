package dca

import (
	bptree "gno.land/p/nt/bptree/v0"
)

// These interfaces are the contract between the proxy realm
// gno.land/r/gnoswap/order/dca and its implementations.
// Keeping them in an immutable package lets every implementation version
// compile against the same definitions.

// IDCAOrder is the implementation interface behind the order/dca proxy.
type IDCAOrder interface {
	IDCAOrderManager
	IDCAOrderExecutor
	IDCAOrderAdmin
	IDCAOrderGetter
}

// IDCAOrderManager covers owner-facing order operations.
type IDCAOrderManager interface {
	// CreateOrder escrows amountPerExecution*totalExecutions of tokenIn,
	// plus the prepaid creation fee,
	// and joins the (tokenIn, tokenOut, interval) group.
	CreateOrder(
		_ int,
		rlm realm,
		inputToken string,
		outputToken string,
		interval int64,
		slotOffset int64,
		amountPerExecution int64,
		executionCount int64,
	) uint64

	// CancelOrder pays accrued output, refunds unsold input,
	// and closes the order. Owner only.
	CancelOrder(_ int, rlm realm, orderID uint64) (refundedAmount int64, claimedAmount int64)

	// Claim pays accrued output to the order owner. Anyone may call it.
	Claim(_ int, rlm realm, orderID uint64) (claimedAmount int64)
}

// IDCAOrderExecutor covers the permissionless keeper entry points.
type IDCAOrderExecutor interface {
	// ExecuteGroup sells the group's per-round input through the router,
	// on the eligible pool with the best quote,
	// after paying the execution fee to the caller.
	// amountOutMin (0 disables it) is the floor quoted for expectedAmountIn.
	// If the group rate changed before execution,
	// the floor is scaled to the actual input.
	// With expectedAmountIn 0, amountOutMin applies unscaled.
	ExecuteGroup(_ int, rlm realm, groupID string, expectedAmountIn int64, amountOutMin int64) (executedAmountIn int64, executedAmountOut int64)

	// ClaimGroupOrders pays accrued output to the owners of up to
	// maxOrderCount orders of a group, after startAfterOrderID in ID order.
	// It returns the number of orders paid or completed,
	// and the cursor for the next call (0 when the group is done).
	ClaimGroupOrders(_ int, rlm realm, groupID string, startAfterOrderID uint64, maxOrderCount int) (claimedOrderCount int, nextCursor uint64)
}

// IDCAOrderAdmin covers admin or governance operations.
type IDCAOrderAdmin interface {
	// SetExecutionFeeRate sets the share of each execution's output,
	// in basis points, sent to the protocol fee realm.
	SetExecutionFeeRate(_ int, rlm realm, executionFeeRate int64)

	// SetSlotStep sets the spacing of the slot offsets
	// new orders may use at interval.
	SetSlotStep(_ int, rlm realm, interval int64, slotStep int64)
}

// IDCAOrderAdmin covers admin/governance configuration.
type IDCAOrderAdmin interface {
	// SetCreationFeeBps sets the creation fee, in bps of an order's total input.
	SetCreationFeeBps(_ int, rlm realm, feeBps int64)
	// SetExecutionFeeBps sets the executor's fee, in bps of a round's input.
	SetExecutionFeeBps(_ int, rlm realm, feeBps int64)
	// AddAllowedInterval and RemoveAllowedInterval manage the intervals new
	// orders may use; existing orders keep their interval.
	AddAllowedInterval(_ int, rlm realm, interval int64)
	RemoveAllowedInterval(_ int, rlm realm, interval int64)
	// SetOrderLimits sets the minimum input per round and maximum rounds per order.
	SetOrderLimits(_ int, rlm realm, minAmountPerExecution int64, maxTotalExecutions int64)
	// WithdrawFee transfers prepaid creation fees to recipient.
	WithdrawFee(_ int, rlm realm, tokenPath string, recipient address, amount int64)

	// SetPriceGuard configures the TWAP price guard of ExecuteGroup.
	// A twapWindow of 0 disables it.
	SetPriceGuard(_ int, rlm realm, twapWindow int64, maxTickDeviation int64)
	// SetExecutionGap sets the minimum gap between a group's rounds,
	// in bps of its interval.
	SetExecutionGap(_ int, rlm realm, minExecutionGapBps int64)

	// SetMaxSettleBatch caps the orders one SettleGroup call examines.
	SetMaxSettleBatch(_ int, rlm realm, maxSettleBatch int64)
}

// IDCAOrderGetter covers read-only queries.
// Returned orders, groups, and configs are copies of the stored state.
type IDCAOrderGetter interface {
	GetOrderJSON(orderID uint64) string
	GetGroupJSON(groupID string) string
	GetConfigJSON() string
	GetClaimable(orderID uint64) int64
	GetPendingFee(tokenPath string) int64
	GetGroupIDs(offset int, count int) string
	GetExecutableGroups(cursor string, count int) string
	GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string
	GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) string
	GetExecutionQuote(groupID string) string
}

// IDCAOrderStore is the persistent storage shared by all versions.
type IDCAOrderStore interface {
	HasOrders() bool
	GetOrders() *bptree.BPTree
	SetOrders(_ int, rlm realm, orders *bptree.BPTree) error

	HasOrdersByOwner() bool
	GetOrdersByOwner() *bptree.BPTree
	SetOrdersByOwner(_ int, rlm realm, ordersByOwner *bptree.BPTree) error

	HasGroups() bool
	GetGroups() *bptree.BPTree
	SetGroups(_ int, rlm realm, groups *bptree.BPTree) error

	HasScheduledGroups() bool
	GetScheduledGroups() *bptree.BPTree
	SetScheduledGroups(_ int, rlm realm, groups *bptree.BPTree) error

	HasPendingFees() bool
	GetPendingFees() *bptree.BPTree
	SetPendingFees(_ int, rlm realm, fees *bptree.BPTree) error

	HasNextOrderID() bool
	GetNextOrderID() uint64
	SetNextOrderID(_ int, rlm realm, id uint64) error

	HasConfig() bool
	GetConfig() *Config
	SetConfig(_ int, rlm realm, config *Config) error

	IsExecuting() bool
	SetExecuting(_ int, rlm realm, executing bool) error

	HasOrdersByGroup() bool
	GetOrdersByGroup() *bptree.BPTree
	SetOrdersByGroup(_ int, rlm realm, ordersByGroup *bptree.BPTree) error

	HasPendingExecutionFees() bool
	GetPendingExecutionFees() *bptree.BPTree
	SetPendingExecutionFees(_ int, rlm realm, pendingExecutionFees *bptree.BPTree) error

	HasExecutionLogs() bool
	GetExecutionLogs() *bptree.BPTree
	SetExecutionLogs(_ int, rlm realm, executionLogs *bptree.BPTree) error
}
