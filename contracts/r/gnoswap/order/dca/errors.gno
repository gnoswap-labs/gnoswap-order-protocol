package dca

// ErrSpoofedRealm is returned when a store write gets a non-current realm.
const ErrSpoofedRealm = "[GNOSWAP-ORDER-DCA-000] spoofed realm"

// ErrNilInitializer is raised by RegisterInitializer for a nil factory.
const ErrNilInitializer = "[GNOSWAP-ORDER-DCA-030] nil initializer"

// ErrUpgradeWhileExecuting is raised by UpgradeImpl during a group swap.
const ErrUpgradeWhileExecuting = "[GNOSWAP-ORDER-DCA-021] cannot upgrade while a group execution is in progress"

// ErrInvalidSwapCallback is returned by a round's swap callback for a call it
// must not pay: not from the pool, outside a round, a second payment, or a
// delta that is not the round's exact input (e.g. a pool without liquidity
// owes nothing).
const ErrInvalidSwapCallback = "[GNOSWAP-ORDER-DCA-036] invalid swap callback"
