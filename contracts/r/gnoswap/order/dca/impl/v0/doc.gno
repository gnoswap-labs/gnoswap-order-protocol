// Package impl is the v0 implementation of the GnoSwap DCA order realm.
// It registers itself with gno.land/r/gnoswap/order/dca at init.
//
// Files:
//   - order.gno: CreateOrder, CancelOrder, Claim
//   - execute.gno: ExecuteGroup, the router swap, and the execution fee deduction
//   - execution_fee.gno: SetExecutionFeeRate and forwarding to the protocol fee realm
//   - pool_selection.gno: choosing the pool of a round
//   - claim_group_orders.gno: ClaimGroupOrders
//   - config.gno: admin configuration and slot steps
//   - getter.gno: read-only queries
//   - assert.gno, utils.gno: shared checks and helpers
//
// ExecuteGroup sells at a pool's spot price, so it is guarded:
//   - price guard: a pool is eligible only while its spot tick is within
//     maxTickDeviation of its TWAP, so a price moved inside the same block
//     (e.g. a sandwich around the round) is not traded on
//   - execution gap: a group's next round is at least minExecutionGapBps of
//     its interval after the previous one, even after a late execution
//   - keeper roles: gno.land/r/gnoswap/order/keeper can restrict rounds
//     to accounts holding a keeper role
//
// Keepers earn storage deposits: each order stores one execution log per
// three rounds at creation, paid by its owner. Claim and ClaimGroupOrders
// release the order's logs whose rounds all executed and delete finished
// orders, which refunds the freed deposit to the transaction signer.
package impl
