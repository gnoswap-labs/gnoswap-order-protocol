// Package impl is the v0 implementation of the GnoSwap DCA order realm.
// It registers itself with gno.land/r/gnoswap/order/dca at init.
//
// Files:
//   - order.gno: CreateOrder, CancelOrder, Claim
//   - execute.gno: ExecuteGroup, the router swap, and the execution fee deduction
//   - execution_fee.gno: SetExecutionFeeRate and forwarding to the protocol fee realm
//   - config.gno: SetSlotStep
//   - pool_selection.gno: choosing the pool of a round
//   - settlement.gno: SettleGroup
//   - config.gno: admin configuration and fee withdrawal
//   - getter.gno: read-only queries
//   - assert.gno, utils.gno: shared checks and helpers
//
// ExecuteGroup sells at a pool's spot price, so it is guarded:
//   - price guard: a pool is eligible only while its spot tick is within
//     maxTwapTickDeviation of its TWAP, so a price moved inside the same block
//     (e.g. a sandwich around the execution) is not traded on
//   - execution gap: a group's next execution is at least minExecutionGapRate
//     of its interval after the previous one, even after a late execution
//
// Keepers earn the execution fee of each round, and the storage deposit of
// the orders they finalize: finished orders are deleted, which refunds their
// deposit to the transaction signer.
package impl
