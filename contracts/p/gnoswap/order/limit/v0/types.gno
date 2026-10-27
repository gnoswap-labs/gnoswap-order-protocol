package limit

import (
	bptree "gno.land/p/nt/bptree/v0"
)

// These interfaces are the contract between the proxy realm
// gno.land/r/gnoswap/order/limit and its implementations.
// Keeping them in an immutable package lets every implementation version
// compile against the same definitions.

// ILimitOrder is the implementation interface behind the limit proxy.
type ILimitOrder interface {
	ILimitOrderManager
	ILimitOrderExecutor
	ILimitOrderAdmin
	ILimitOrderGetter
}

// ILimitOrderManager covers owner-facing order operations.
type ILimitOrderManager interface {
	// CreateOrder escrows amountIn of tokenIn for a direct-pool swap to tokenOut,
	// snapshotting the current execution fee rate.
	CreateOrder(
		_ int,
		rlm realm,
		tokenIn string,
		tokenOut string,
		amountIn int64,
		minAmountOut int64,
		slippageBps int64,
		expiredAt int64,
	) uint64

	// CancelOrder refunds the remaining input to the owner. Owner only.
	// Past the deadline it still refunds and marks the order EXPIRED.
	CancelOrder(_ int, rlm realm, orderID uint64) (refundIn int64)
}

// ILimitOrderExecutor covers keeper-authorized execution and public cleanup.
type ILimitOrderExecutor interface {
	// ExecuteOrder fills amountIn through the caller-supplied direct route
	// tokenIn:tokenOut:fee and pays the owner and the recipient configured
	// at the time the execution fee is transferred. No route is stored or selected.
	// Shared keeper policy gates callers.
	ExecuteOrder(_ int, rlm realm, orderID uint64, amountIn int64, routePath string) (actualInput int64, routerNetOutput int64)

	// CleanupExpiredOrders examines at most min(maxOrders, MaxCleanupBatch)
	// orders after startAfterOrderID in ID order and refunds expired ones.
	// It returns the number expired and the last examined ID while more
	// remain, or 0 when the scan is exhausted.
	CleanupExpiredOrders(_ int, rlm realm, startAfterOrderID uint64, maxOrders int) (expired int, nextCursor uint64)
}

// ILimitOrderAdmin covers admin/governance configuration.
// Changes apply to subsequent orders, cleanups, or fee transfers.
type ILimitOrderAdmin interface {
	// SetExecutionFeeBps sets the execution fee snapshotted into new orders,
	// in bps of gross output.
	SetExecutionFeeBps(_ int, rlm realm, feeBps int64)
	// SetOrderDeadlines sets the allowed order duration range, in seconds.
	SetOrderDeadlines(_ int, rlm realm, minDuration int64, maxDuration int64)
	// SetMaxCleanupBatch caps the orders one CleanupExpiredOrders call examines.
	SetMaxCleanupBatch(_ int, rlm realm, maxOrders int64)
	// SetFeeRecipient changes the recipient used for fee transfers immediately.
	SetFeeRecipient(_ int, rlm realm, recipient address)
}

// ILimitOrderGetter covers read-only queries.
// JSON getters are meant for off-chain executors and indexers.
type ILimitOrderGetter interface {
	GetOrderJSON(orderID uint64) string
	GetConfigJSON() string
	GetOrderIDs(startAfterID uint64, count int) string
	GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string
	GetExecutionQuote(orderID uint64, amountIn int64, routePath string) string
}

// ILimitOrderStore is the persistent storage shared by all versions.
// Typed accessors are fixed at deployment,
// so later versions add state through the Extension accessors.
type ILimitOrderStore interface {
	HasOrders() bool
	GetOrders() *bptree.BPTree
	SetOrders(_ int, rlm realm, orders *bptree.BPTree) error

	HasOrdersByOwner() bool
	GetOrdersByOwner() *bptree.BPTree
	SetOrdersByOwner(_ int, rlm realm, ordersByOwner *bptree.BPTree) error

	HasNextOrderID() bool
	GetNextOrderID() uint64
	SetNextOrderID(_ int, rlm realm, id uint64) error

	HasConfig() bool
	GetConfig() *Config
	SetConfig(_ int, rlm realm, config *Config) error

	HasExtension(key string) bool
	GetExtension(key string) (any, error)
	SetExtension(_ int, rlm realm, key string, value any) error
	DeleteExtension(_ int, rlm realm, key string) error
}
