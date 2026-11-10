// Package harness is a test-only realm shared by the DCA scenario filetests
// in tests/scenario/dca. It is never deployed: it imports the testing
// stdlib, so it only builds inside the gno test runner (`gno lint` outside
// a test reports that import), and `make lint` only lints contracts/.
//
// It keeps an independent model of every DCA order and group and checks the
// realm against it after each state change: escrow balances per token,
// claimable output, debt, three-round execution logs, round, accumulator,
// orderAmount, schedule, and every transfer of a round (the whole input
// swapped on the pool, without the router; the whole output credited to
// the orders; nothing to the executor), and each payout's execution fee at
// the order's snapshotted rate, held pending until a round or
// CollectPendingExecutionFee forwards it to protocol_fee.
//
// Setup grants the DCA keeper role to KeeperAddr: rounds are keeper-only
// from deployment.
//
// # Caller identity
//
// testing.SetRealm only takes effect in the filetest's main frame, so the
// action helpers here act as whoever main set last:
//
//	testing.SetRealm(aliceRealm)
//	order := harness.Create(0, cur, harness.FooPath, harness.BarPath, 60, 0, 1000, 3)
//
//	testing.SetRealm(harness.KeeperRealm)
//	harness.Execute(0, cur, order.GroupID)
//
// Helpers take the filetest's realm as `_ int, rlm realm` (cross-calls go
// through cross(rlm)). Users are funded from the harness's own balance,
// filled once by Setup, so no identity switch is needed inside a helper.
//
// Assertions panic, so a failure aborts the filetest.
package harness
