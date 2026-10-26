package limit

// ErrUpgradeWhileExecuting is raised by UpgradeImpl while an order execution
// is inside its router swap.
const ErrUpgradeWhileExecuting = "[GNOSWAP-ORDER-LIMIT-027] cannot upgrade while an order execution is in progress"

// ErrSpoofedRealm is returned when a store write gets a non-current realm.
const ErrSpoofedRealm = "[GNOSWAP-ORDER-LIMIT-029] spoofed realm"
