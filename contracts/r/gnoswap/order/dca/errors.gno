package dca

// ErrSpoofedRealm is returned when a store write gets a non-current realm.
const ErrSpoofedRealm = "[GNOSWAP-ORDER-DCA-000] spoofed realm"

// ErrUpgradeWhileExecuting is raised by UpgradeImpl during a group swap.
const ErrUpgradeWhileExecuting = "[GNOSWAP-ORDER-DCA-021] cannot upgrade while a group execution is in progress"
