// Package dca holds the immutable building blocks of the GnoSwap DCA
// (dollar-cost averaging) order realm:
//
//   - types.gno: interfaces between the proxy and its implementations
//   - order.gno, group.gno, config.gno: domain types stored by the realm
//   - math.gno: scheduling, accumulator, settlement, and fee math
//   - keys.gno: B+tree key encodings
//
// Nothing here holds state. Storage, authorization, and token transfers live
// in gno.land/r/gnoswap/order/dca and its implementations under impl/.
//
// Accounting: orders selling the same token for the same token at the same
// interval share a group. Each round sells the sum of the active orders'
// per-round input and adds the output per unit of input, scaled by 2^128,
// to the group accumulator. An order owns
//
//	amountPerExecution * (acc(endRound) - accDebtX128) / 2^128
//
// of output, where accDebtX128 is the accumulator at its last settlement.
package dca
