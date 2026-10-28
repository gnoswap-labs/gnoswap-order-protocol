// Package impl is the v0 implementation of the GnoSwap DCA order realm.
// It registers itself with gno.land/r/gnoswap/order/dca at init.
//
// Files:
//   - order.gno: CreateOrder, CancelOrder, Claim
//   - execute.gno: ExecuteGroup, the router swap, and the execution fee deduction
//   - execution_fee.gno: SetExecutionFeeRate and forwarding to the protocol fee realm
//   - config.gno: SetSlotStep
//   - pool_selection.gno: choosing the pool of a round
//   - claim_group_orders.gno: ClaimGroupOrders
//   - getter.gno: read-only queries
//   - assert.gno, utils.gno: shared checks and helpers
//
// Keepers earn storage deposits: each order stores one execution log per
// three rounds at creation, paid by its owner. Claim and ClaimGroupOrders
// release the order's logs whose rounds all executed and delete finished
// orders, which refunds the freed deposit to the transaction signer.
package impl
