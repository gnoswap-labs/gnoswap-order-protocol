package limit

// ErrSpoofedRealm is returned when a store write gets a non-current realm.
const ErrSpoofedRealm = "[GNOSWAP-ORDER-LIMIT-000] spoofed realm"

// ErrUpgradeWhileExecuting is raised by UpgradeImpl while an order execution
// is inside its router swap.
const ErrUpgradeWhileExecuting = "[GNOSWAP-ORDER-LIMIT-025] cannot upgrade while an order execution is in progress"
