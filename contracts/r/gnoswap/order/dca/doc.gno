// Package dca is the GnoSwap DCA (dollar-cost averaging) order realm.
//
// Users escrow inputToken and sell amountPerExecution of it for outputToken
// every interval, executionCount times, at a chosen slot of the interval
// (e.g. 09:00 UTC daily). Orders of the same pair, interval, and slot
// form a group that keepers execute in one router swap per round, on the
// pair's best pool. The execution fee, paid to the keeper, and the protocol
// fee are deducted from each round's swap output, like the router's swap fee,
// and the rest accrues to orders and is paid by Claim, or by keepers through
// ClaimGroupOrders.
//
// This package is the permanent entry point. It owns the escrow address, the
// KV store shared by every version, and the upgrade switch; the business
// logic lives in a registered implementation (impl/v0).
//
// Files:
//   - proxy.gno: state-changing entry points
//   - getter.gno: read-only queries
//   - store.gno: KV store and store keys
//   - state.gno: realm state and the active implementation
//   - upgrade.gno: implementation registration and upgrades
package dca
