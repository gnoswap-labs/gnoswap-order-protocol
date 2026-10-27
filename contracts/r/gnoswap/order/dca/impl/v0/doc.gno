// Package impl is the v0 implementation of the GnoSwap DCA order realm.
// It registers itself with gno.land/r/gnoswap/order/dca at init.
//
// Files:
//   - order.gno: CreateOrder, CancelOrder, Claim
//   - execute.gno: ExecuteGroup, the router swap, and the protocol fee deduction
//   - protocol_fee.gno: SetProtocolFeeRate and forwarding to the protocol fee realm
//   - pool_selection.gno: choosing the pool of a round
//   - claim_group_orders.gno: ClaimGroupOrders
//   - getter.gno: read-only queries
//   - assert.gno, utils.gno: shared checks and helpers
//
// Keepers earn the storage deposit of the orders they finalize:
// finished orders are deleted, which refunds their deposit
// to the transaction signer.
package impl
