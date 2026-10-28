// Package impl is the v0 implementation of the GnoSwap DCA order realm.
// It registers itself with gno.land/r/gnoswap/order/dca at init.
//
// Files:
//   - order.gno: CreateOrder, CancelOrder, Claim
//   - execute.gno: ExecuteGroup, the router swap, and the fee deduction
//   - protocol_fee.gno: SetProtocolFeeRate and forwarding to the protocol fee realm
//   - pool_selection.gno: choosing the pool of a round
//   - claim_group_orders.gno: ClaimGroupOrders
//   - config.gno: admin configuration and slot steps
//   - getter.gno: read-only queries
//   - assert.gno, utils.gno: shared checks and helpers
//
// The executed amount is protected by the best-quote pool selection and the
// keeper's amountOutMin, scaled to the actual input. The execution gap keeps
// a group's next execution at least minExecutionGapRate of its interval after
// the previous one, even after a late execution.
//
// Keepers earn the execution fee of each execution, a share of its swap
// output, and storage deposits:
// each order stores one execution log per round at creation, paid by its
// owner. Claim and ClaimGroupOrders release the order's logs of executed
// rounds and delete finished orders, which refunds the freed deposit to the
// transaction signer.
package impl
