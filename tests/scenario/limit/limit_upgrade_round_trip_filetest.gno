// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	implv1 "gno.land/r/gnoswap/order/limit/impl/v1"
	"gno.land/r/gnoswap/order/whitelist"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	roundTripFooPath          = "gno.land/r/onbloc/foo.FOO"
	roundTripBarPath          = "gno.land/r/onbloc/bar.BAR"
	roundTripMaxApprove int64 = 9223372036854775806
	roundTripV1               = "gno.land/r/gnoswap/order/limit/impl/v1"
	roundTripV0               = "gno.land/r/gnoswap/order/limit/impl/v0"
)

var (
	roundTripAdmin       = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	roundTripOwner       = testutils.TestAddress("round-trip-owner")
	roundTripKeeper      = testutils.TestAddress("round-trip-keeper")
	roundTripCleaner     = testutils.TestAddress("round-trip-cleaner")
	roundTripProtocolFee = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
)

type roundTripLedger struct {
	ownerFoo, ownerBar                         int64
	ownerFooAllowance, ownerBarAllowance       int64
	escrowFoo, escrowBar                       int64
	pendingFoo, pendingBar                     int64
	protocolFoo, protocolBar                   int64
	protocolAllowanceFoo, protocolAllowanceBar int64
}

type roundTripSnapshot struct {
	config plimit.Config
	ledger roundTripLedger
	ids    [3]uint64
	orders [3]plimit.Order
	count  int
}

type roundTripState struct {
	order1, expiryBeforeV1, order3, expiryAfterRollback, order5 uint64
	order1Expiry, order3Expiry, order5Expiry                    int64
	startOwnerFoo, startOwnerBar                                int64
	startEscrowFoo, startEscrowBar                              int64
	startProtocolBar                                            int64
	gross1, fee1                                                int64
	gross3, fee3                                                int64
	gross5, fee5                                                int64
	forwardSnapshot                                             roundTripSnapshot
	rollbackSnapshot                                            roundTripSnapshot
}

func main(cur realm) {
	state := setupLimitUpgradeRoundTrip(cur)
	prepareV0Orders(cur, state)
	upgradeToV1(cur, state)
	continueOrdersOnV1(cur, state)
	cleanupOnV1(cur, state)
	createV1ExpiryCandidate(cur, state)
	rejectV1AfterPoolRemoval(cur, state)
	rollbackToV0(cur, state)
	rejectV0AfterRollback(cur, state)
	continueOrdersAfterRollback(cur, state)
	cleanupAfterRollback(cur, state)
	flushPendingFees(cur, state)
	finalizeRoundTrip(cur, state)
	proveCancellationAfterPoolRemoval(cur, state)
	println("[SCENARIO] done")
}

func setupLimitUpgradeRoundTrip(cur realm) *roundTripState {
	state := &roundTripState{}

	h.RegisterName(roundTripAdmin, "admin")
	h.RegisterName(roundTripOwner, "owner")
	h.RegisterName(roundTripKeeper, "keeper")
	h.RegisterName(roundTripCleaner, "cleaner")
	h.RegisterName(roundTripProtocolFee, "ProtocolFee")

	adminRealm := testing.NewUserRealm(roundTripAdmin)
	ownerRealm := testing.NewUserRealm(roundTripOwner)
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, roundTripFooPath, roundTripOwner, 10_000)
	h.Fund(0, cur, roundTripBarPath, roundTripOwner, 10_000)
	lo.SetExecutionFeeRate(cross(cur), 50)
	lo.SetOrderDeadlines(cross(cur), 10, 10800)
	lo.SetMaxCleanupBatchSize(cross(cur), 10)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, roundTripKeeper)

	h.Mint(0, cur, 500, "1000000")
	testing.SetRealm(ownerRealm)
	foo.Approve(cross(cur), lo.Address(), roundTripMaxApprove)

	state.startOwnerFoo = foo.BalanceOf(roundTripOwner)
	state.startOwnerBar = bar.BalanceOf(roundTripOwner)
	state.startEscrowFoo = foo.BalanceOf(lo.Address())
	state.startEscrowBar = bar.BalanceOf(lo.Address())
	state.startProtocolBar = bar.BalanceOf(roundTripProtocolFee)

	assertRoundTripConfig(50, 10, 10800, 10)
	h.Eq(roundTripV0, lo.GetImplementationPackagePath())
	h.Eq(0, implv1.InitializeCount())
	h.Detail("v1 initializer runs", implv1.InitializeCount())
	h.PrintConfig()

	return state
}

func prepareV0Orders(cur realm, state *roundTripState) {
	println("[SCENARIO] 1. V0 partially fills a long-lived order while ProtocolFee is halted")
	testing.SetRealm(testing.NewUserRealm(roundTripOwner))

	state.order1Expiry = time.Now().Unix() + 3600
	state.order1 = h.Create(0, cur, roundTripFooPath, roundTripBarPath, 1000, 900, 0, state.order1Expiry)
	h.Eq(uint64(1), state.order1)
	h.Eq(int64(50), lo.GetOrder(state.order1).ExecutionFeeRate())

	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	_, output, totalFee := executeRoundTripFill(cur, state.order1, 400)
	state.gross1 += output
	state.fee1 = totalFee
	h.Ok(state.fee1 > 0, "the pre-upgrade fill must accrue a positive execution fee")
	h.Eq(state.fee1, lo.GetPendingExecutionFeeAmount(roundTripBarPath))
	h.Eq(state.fee1, bar.BalanceOf(lo.Address())-state.startEscrowBar)
	h.Eq(state.startProtocolBar, bar.BalanceOf(roundTripProtocolFee))

	testing.SetRealm(testing.NewUserRealm(roundTripOwner))

	state.expiryBeforeV1 = h.Create(
		0, cur, roundTripFooPath, roundTripBarPath, 700, 630, 0, time.Now().Unix()+30,
	)
	h.Eq(uint64(2), state.expiryBeforeV1)
	h.Eq(int64(50), lo.GetOrder(state.expiryBeforeV1).ExecutionFeeRate())
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.order1).Status(time.Now().Unix()))
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(state.expiryBeforeV1).Status(time.Now().Unix()))
	assertRoundTripCustody(state, []uint64{state.order1, state.expiryBeforeV1})
	println()
}

func upgradeToV1(cur realm, state *roundTripState) {
	println("[SCENARIO] 2. Independent V1 activates over detached orders, config, pending fees, custody and allowances")

	state.forwardSnapshot = captureRoundTripSnapshot(
		state, state.order1, state.expiryBeforeV1,
	)

	h.Eq(roundTripV0, lo.GetImplementationPackagePath())

	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	lo.UpgradeImpl(cross(cur), roundTripV1)
	h.Eq(roundTripV1, lo.GetImplementationPackagePath())
	h.Eq(1, implv1.InitializeCount())
	h.Detail("v1 initializer runs", implv1.InitializeCount())
	assertRoundTripSnapshot(state.forwardSnapshot, state)
	h.Info("the independent v1 initializer retained the shared persistent store")
	h.PrintOrder(state.order1)
	h.PrintOrder(state.expiryBeforeV1)
	h.PrintEscrow()
	println()
}

func continueOrdersOnV1(cur realm, state *roundTripState) {
	println("[SCENARIO] 3. Independent V1 continues the old fee snapshot and creates a new order under changed config")
	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	_, output, totalFee := executeRoundTripFill(cur, state.order1, 200)
	state.gross1 += output
	state.fee1 = totalFee
	h.Eq(int64(50), lo.GetOrder(state.order1).ExecutionFeeRate())

	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	lo.SetExecutionFeeRate(cross(cur), 80)
	lo.SetOrderDeadlines(cross(cur), 1, 7200)
	lo.SetMaxCleanupBatchSize(cross(cur), 2)
	assertRoundTripConfig(80, 1, 7200, 2)

	testing.SetRealm(testing.NewUserRealm(roundTripOwner))

	state.order3Expiry = time.Now().Unix() + 3600
	state.order3 = h.Create(0, cur, roundTripFooPath, roundTripBarPath, 1000, 900, 0, state.order3Expiry)
	h.Eq(uint64(3), state.order3)
	h.Eq(int64(80), lo.GetOrder(state.order3).ExecutionFeeRate())
	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	_, output, totalFee = executeRoundTripFill(cur, state.order3, 400)
	state.gross3 += output
	state.fee3 = totalFee
	h.Ok(state.fee3 > 0, "the v1 order must accrue a positive execution fee")
	h.Eq(int64(50), lo.GetOrder(state.order1).ExecutionFeeRate())
	h.Eq(int64(80), lo.GetOrder(state.order3).ExecutionFeeRate())
	assertRoundTripCustody(state, []uint64{state.order1, state.expiryBeforeV1, state.order3})
	println()
}

func cleanupOnV1(cur realm, state *roundTripState) {
	println("[SCENARIO] 4. V1 cleanup settles an actually expired order without disturbing live custody")
	testing.SkipHeights(7)
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(state.expiryBeforeV1).Status(time.Now().Unix()))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.order1).Status(time.Now().Unix()))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.order3).Status(time.Now().Unix()))
	testing.SetRealm(testing.NewUserRealm(roundTripCleaner))

	refundedBefore := foo.BalanceOf(roundTripOwner)
	escrowBefore := foo.BalanceOf(lo.Address())
	count, cursor := h.Cleanup(0, cur, 0, 99)
	h.Eq(1, count)
	h.Eq(uint64(2), cursor)
	h.Eq(refundedBefore+700, foo.BalanceOf(roundTripOwner))
	h.Eq(escrowBefore-700, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(state.expiryBeforeV1) == nil)
	h.OrderIndexes(false,
		lo.GetOrders().Has(plimit.OrderKey(state.expiryBeforeV1)),
		lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, state.expiryBeforeV1)),
	)
	assertRoundTripOrder(state.order1, 600, 400, state.gross1, state.fee1, 50)
	assertRoundTripOrder(state.order3, 400, 600, state.gross3, state.fee3, 80)
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.order1)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, state.order1)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.order3)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, state.order3)))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Eq(state.fee1+state.fee3, lo.GetPendingExecutionFeeAmount(roundTripBarPath))
	h.Eq(state.startProtocolBar, bar.BalanceOf(roundTripProtocolFee))
	assertRoundTripCustody(state, []uint64{state.order1, state.order3})
	h.Info("batch-limited cleanup refunded only the expired candidate and retained both live orders")
	h.PrintOrder(state.order1)
	h.PrintOrder(state.order3)
	h.PrintEscrow()
	println()
}

func createV1ExpiryCandidate(cur realm, state *roundTripState) {
	println("[SCENARIO] 5. V1 adds another short-lived order so cleanup can be exercised after rollback")
	testing.SetRealm(testing.NewUserRealm(roundTripOwner))

	state.expiryAfterRollback = h.Create(
		0, cur, roundTripFooPath, roundTripBarPath, 500, 450, 0, time.Now().Unix()+30,
	)
	h.Eq(uint64(4), state.expiryAfterRollback)
	h.Eq(int64(80), lo.GetOrder(state.expiryAfterRollback).ExecutionFeeRate())
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(state.expiryAfterRollback).Status(time.Now().Unix()))
	assertRoundTripCustody(state, []uint64{state.order1, state.order3, state.expiryAfterRollback})
	println()
}
func rejectV1AfterPoolRemoval(cur realm, state *roundTripState) {
	println("[SCENARIO] 6. V1 enforces the removed Limit pool for new orders and fills")
	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetLimit, pool.GetPoolPath(roundTripFooPath, roundTripBarPath, 500))

	assertRoundTripWhitelistRejected(cur, state.expiryAfterRollback)
	println()
}

func rollbackToV0(cur realm, state *roundTripState) {
	println("[SCENARIO] 6. V0 rollback retains detached v1-era snapshots, configuration and pending custody")

	state.rollbackSnapshot = captureRoundTripSnapshot(
		state, state.order1, state.order3, state.expiryAfterRollback,
	)

	h.Eq(roundTripV1, lo.GetImplementationPackagePath())

	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	lo.UpgradeImpl(cross(cur), roundTripV0)
	h.Eq(roundTripV0, lo.GetImplementationPackagePath())
	h.Eq(1, implv1.InitializeCount())
	h.Detail("v1 initializer runs", implv1.InitializeCount())
	assertRoundTripSnapshot(state.rollbackSnapshot, state)
	h.Eq(true, lo.GetOrder(state.expiryBeforeV1) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.expiryBeforeV1)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, state.expiryBeforeV1)))
	h.Info("rollback preserved the stateful implementation data without reinitializing it")
	h.PrintOrder(state.order1)
	h.PrintOrder(state.order3)
	h.PrintOrder(state.expiryAfterRollback)
	h.PrintEscrow()
	println()
}

func rejectV0AfterRollback(cur realm, state *roundTripState) {
	println("[SCENARIO] 7. V0 rollback retains the Limit pool removal for new orders and fills")
	assertRoundTripWhitelistRejected(cur, state.expiryAfterRollback)

	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetLimit, pool.GetPoolPath(roundTripFooPath, roundTripBarPath, 500))
	println()
}

func assertRoundTripWhitelistRejected(cur realm, orderID uint64) {
	testing.SetRealm(testing.NewUserRealm(roundTripOwner))
	ownerBefore := foo.BalanceOf(roundTripOwner)
	escrowBefore := foo.BalanceOf(lo.Address())
	allowanceBefore := foo.Allowance(roundTripOwner, lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-025]", func() {
		lo.CreateOrder(cross(cur), roundTripFooPath, roundTripBarPath, 100, 90, 0, time.Now().Unix()+3600, roundTripFooPath)
	})
	h.Eq(ownerBefore, foo.BalanceOf(roundTripOwner))
	h.Eq(escrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBefore, foo.Allowance(roundTripOwner, lo.Address()))

	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	order := lo.GetOrder(orderID)
	before := *order
	ownerOutBefore := bar.BalanceOf(roundTripOwner)
	proxyInputBefore := foo.BalanceOf(lo.Address())
	proxyOutputBefore := bar.BalanceOf(lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-025]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 100, 500, "0")
	})
	h.Eq(before, *lo.GetOrder(orderID))
	h.Eq(ownerOutBefore, bar.BalanceOf(roundTripOwner))
	h.Eq(proxyInputBefore, foo.BalanceOf(lo.Address()))
	h.Eq(proxyOutputBefore, bar.BalanceOf(lo.Address()))
}

func continueOrdersAfterRollback(cur realm, state *roundTripState) {
	println("[SCENARIO] 7. V0 continues both prior fee snapshots and creates order 5 with the new rate")
	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	_, output, totalFee := executeRoundTripFill(cur, state.order1, 200)
	state.gross1 += output
	state.fee1 = totalFee
	_, output, totalFee = executeRoundTripFill(cur, state.order3, 200)
	state.gross3 += output
	state.fee3 = totalFee
	h.Eq(int64(50), lo.GetOrder(state.order1).ExecutionFeeRate())
	h.Eq(int64(80), lo.GetOrder(state.order3).ExecutionFeeRate())

	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	lo.SetExecutionFeeRate(cross(cur), 20)
	assertRoundTripConfig(20, 1, 7200, 2)
	testing.SetRealm(testing.NewUserRealm(roundTripOwner))

	state.order5Expiry = time.Now().Unix() + 3600
	state.order5 = h.Create(0, cur, roundTripFooPath, roundTripBarPath, 1000, 900, 0, state.order5Expiry)
	h.Eq(uint64(5), state.order5)
	h.Eq(int64(20), lo.GetOrder(state.order5).ExecutionFeeRate())
	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	_, output, totalFee = executeRoundTripFill(cur, state.order5, 400)
	state.gross5 += output
	state.fee5 = totalFee
	h.Eq(int64(50), lo.GetOrder(state.order1).ExecutionFeeRate())
	h.Eq(int64(80), lo.GetOrder(state.order3).ExecutionFeeRate())
	h.Eq(int64(20), lo.GetOrder(state.order5).ExecutionFeeRate())
	h.Eq(true, lo.GetPendingExecutionFeeAmount(roundTripBarPath) > 0)
	h.Eq(state.startProtocolBar, bar.BalanceOf(roundTripProtocolFee))
	println()
}

func cleanupAfterRollback(cur realm, state *roundTripState) {
	println("[SCENARIO] 8. V0 cleanup refunds only the expired v1-created order and retains live orders")
	testing.SkipHeights(7)
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(state.expiryAfterRollback).Status(time.Now().Unix()))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.order1).Status(time.Now().Unix()))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.order3).Status(time.Now().Unix()))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.order5).Status(time.Now().Unix()))

	liveBeforeCleanup := [3]plimit.Order{
		*lo.GetOrder(state.order1), *lo.GetOrder(state.order3), *lo.GetOrder(state.order5),
	}
	ownerBeforeCleanup := foo.BalanceOf(roundTripOwner)
	escrowBeforeCleanup := foo.BalanceOf(lo.Address())
	pendingBeforeCleanup := lo.GetPendingExecutionFeeAmount(roundTripBarPath)

	testing.SetRealm(testing.NewUserRealm(roundTripCleaner))

	count, cursor := h.Cleanup(0, cur, 3, 99)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Eq(ownerBeforeCleanup+500, foo.BalanceOf(roundTripOwner))
	h.Eq(escrowBeforeCleanup-500, foo.BalanceOf(lo.Address()))
	h.Eq(pendingBeforeCleanup, lo.GetPendingExecutionFeeAmount(roundTripBarPath))
	h.Eq(true, lo.GetOrder(state.expiryAfterRollback) == nil)
	h.OrderIndexes(false,
		lo.GetOrders().Has(plimit.OrderKey(state.expiryAfterRollback)),
		lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, state.expiryAfterRollback)),
	)

	for i, id := range []uint64{state.order1, state.order3, state.order5} {
		order := lo.GetOrder(id)
		h.Ok(order != nil, "cleanup must preserve an unrelated live order")
		h.Eq(liveBeforeCleanup[i], *order)
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(id)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, id)))
	}

	h.Eq(3, lo.GetOrders().Size())
	h.Eq(3, lo.GetOrdersByOwner().Size())
	assertRoundTripCustody(state, []uint64{state.order1, state.order3, state.order5})
	h.Info("rollback-era cleanup refunded only the expired order and preserved three unrelated live orders")
	h.PrintOrder(state.order1)
	h.PrintOrder(state.order3)
	h.PrintOrder(state.order5)
	h.PrintEscrow()
	println()
}

func flushPendingFees(cur realm, state *roundTripState) {
	println("[SCENARIO] 9. A post-rollback fill forwards every pending fee exactly once")

	pendingBeforeFlush := lo.GetPendingExecutionFeeAmount(roundTripBarPath)
	h.Ok(pendingBeforeFlush > 0, "positive execution fees must remain pending across both implementation switches")
	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)

	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	protocolBefore := bar.BalanceOf(roundTripProtocolFee)
	priorFee5 := state.fee5
	_, output, totalFee := executeRoundTripFill(cur, state.order5, 600)
	state.gross5 += output
	state.fee5 = totalFee
	h.Eq(pendingBeforeFlush+state.fee5-priorFee5, bar.BalanceOf(roundTripProtocolFee)-protocolBefore)
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(roundTripBarPath))
	h.Eq(state.startEscrowBar, bar.BalanceOf(lo.Address()))
	h.Info("the new fill forwarded both retained pending fees and its own incremental fee")
	println()
}

func finalizeRoundTrip(cur realm, state *roundTripState) {
	println("[SCENARIO] 10. Final fills settle exact cumulative outputs, fees, indexes, allowances and custody")
	testing.SetRealm(testing.NewUserRealm(roundTripKeeper))

	protocolBefore := bar.BalanceOf(roundTripProtocolFee)
	priorFee1 := state.fee1
	_, output, totalFee := executeRoundTripFill(cur, state.order1, 200)
	state.gross1 += output
	state.fee1 = totalFee
	h.Eq(state.fee1-priorFee1, bar.BalanceOf(roundTripProtocolFee)-protocolBefore)

	protocolBefore = bar.BalanceOf(roundTripProtocolFee)
	priorFee3 := state.fee3
	_, output, totalFee = executeRoundTripFill(cur, state.order3, 400)
	state.gross3 += output
	state.fee3 = totalFee
	h.Eq(state.fee3-priorFee3, bar.BalanceOf(roundTripProtocolFee)-protocolBefore)

	h.Eq(state.startOwnerBar+state.gross1+state.gross3+state.gross5-state.fee1-state.fee3-state.fee5, bar.BalanceOf(roundTripOwner))
	h.Eq(state.startOwnerFoo-3000, foo.BalanceOf(roundTripOwner))
	h.Eq(state.startProtocolBar+state.fee1+state.fee3+state.fee5, bar.BalanceOf(roundTripProtocolFee))
	h.Eq(true, lo.GetOrder(state.order1) == nil)
	h.Eq(true, lo.GetOrder(state.order3) == nil)
	h.Eq(true, lo.GetOrder(state.order5) == nil)

	for _, id := range []uint64{state.order1, state.order3, state.order5} {
		h.OrderIndexes(false,
			lo.GetOrders().Has(plimit.OrderKey(id)),
			lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, id)),
		)
	}

	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(roundTripBarPath))
	h.Eq(state.startEscrowFoo, foo.BalanceOf(lo.Address()))
	h.Eq(state.startEscrowBar, bar.BalanceOf(lo.Address()))
	h.Eq(roundTripMaxApprove-4200, foo.Allowance(roundTripOwner, lo.Address()))
	assertNoRoundTripProtocolAllowances()
	h.Info("cumulative order fees were forwarded once without charging pending fees to owners again")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(roundTripProtocolFee)-state.startProtocolBar)
	h.PrintEscrow()
	println()
}
func proveCancellationAfterPoolRemoval(cur realm, state *roundTripState) {
	println("[SCENARIO] 11. Removing the Limit pool does not prevent cancellation or refund")
	testing.SetRealm(testing.NewUserRealm(roundTripOwner))

	id := h.Create(0, cur, roundTripFooPath, roundTripBarPath, 100, 90, 0, time.Now().Unix()+3600)
	ownerBefore := foo.BalanceOf(roundTripOwner)
	escrowBefore := foo.BalanceOf(lo.Address())

	testing.SetRealm(testing.NewUserRealm(roundTripAdmin))
	whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetLimit, pool.GetPoolPath(roundTripFooPath, roundTripBarPath, 500))
	testing.SetRealm(testing.NewUserRealm(roundTripOwner))
	h.Eq(int64(100), lo.CancelOrder(cross(cur), id))
	h.Eq(ownerBefore+100, foo.BalanceOf(roundTripOwner))
	h.Eq(escrowBefore-100, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(id) == nil)
	println()
}

func executeRoundTripFill(cur realm, id uint64, amount int64) (int64, int64, int64) {
	before := lo.GetOrder(id)
	h.Ok(before != nil, "fill requires a live order")
	ownerFooBefore := foo.BalanceOf(before.Owner())
	ownerBarBefore := bar.BalanceOf(before.Owner())
	escrowFooBefore := foo.BalanceOf(lo.Address())
	escrowBarBefore := bar.BalanceOf(lo.Address())
	pendingBefore := lo.GetPendingExecutionFeeAmount(before.TokenOut())
	protocolBefore := bar.BalanceOf(roundTripProtocolFee)
	rate := before.ExecutionFeeRate()

	input, output := h.Execute(0, cur, id, amount, 500, "0")
	h.Eq(amount, input)

	cumulativeGross := before.GrossOutput() + output
	cumulativeFee := h.FeeFor(cumulativeGross, rate)
	feeDelta := cumulativeFee - before.ExecutionFee()
	h.Eq(ownerBarBefore+output-feeDelta, bar.BalanceOf(before.Owner()))
	h.Eq(ownerFooBefore, foo.BalanceOf(before.Owner()))
	h.Eq(escrowFooBefore-amount, foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(lo.Address(), roundTripProtocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), roundTripProtocolFee))

	pendingAfter := lo.GetPendingExecutionFeeAmount(before.TokenOut())
	forwarded := int64(0)

	if pendingAfter == pendingBefore+feeDelta {
		h.Eq(protocolBefore, bar.BalanceOf(roundTripProtocolFee))
	} else {
		h.Eq(int64(0), pendingAfter)

		forwarded = pendingBefore + feeDelta
		h.Eq(protocolBefore+forwarded, bar.BalanceOf(roundTripProtocolFee))
	}

	h.Eq(escrowBarBefore+feeDelta-forwarded, bar.BalanceOf(lo.Address()))

	after := lo.GetOrder(id)
	if amount == before.RemainingInput() {
		h.Eq(true, after == nil)
		h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
		h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(before.Owner(), id)))
	} else {
		h.Ok(after != nil, "partial fill must retain the order")
		h.Eq(before.FilledInput()+amount, after.FilledInput())
		h.Eq(before.RemainingInput()-amount, after.RemainingInput())
		h.Eq(cumulativeGross, after.GrossOutput())
		h.Eq(cumulativeFee, after.ExecutionFee())
		h.Eq(rate, after.ExecutionFeeRate())
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(id)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(before.Owner(), id)))
	}

	return input, output, cumulativeFee
}

func captureRoundTripSnapshot(state *roundTripState, ids ...uint64) roundTripSnapshot {
	snapshot := roundTripSnapshot{config: *lo.GetConfig(), ledger: currentRoundTripLedger()}
	if len(ids) > len(snapshot.ids) {
		panic("round-trip snapshot has too many orders")
	}

	snapshot.count = len(ids)
	for i, id := range ids {
		order := lo.GetOrder(id)
		h.Ok(order != nil, "switch snapshot requires every order to be live")

		snapshot.ids[i] = id
		snapshot.orders[i] = *order
	}

	assertRoundTripCustodyFromSnapshot(snapshot, state)

	return snapshot
}

func assertRoundTripSnapshot(snapshot roundTripSnapshot, state *roundTripState) {
	h.Eq(snapshot.config, *lo.GetConfig())
	h.Eq(snapshot.ledger, currentRoundTripLedger())
	h.Eq(snapshot.count, lo.GetOrders().Size())
	h.Eq(snapshot.count, lo.GetOrdersByOwner().Size())

	for i := 0; i < snapshot.count; i++ {
		id := snapshot.ids[i]
		current := lo.GetOrder(id)
		h.Ok(current != nil, "implementation switch must preserve every snapshotted order")
		h.Eq(snapshot.orders[i], *current)
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(id)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(roundTripOwner, id)))
	}

	assertRoundTripCustodyFromSnapshot(snapshot, state)
	assertRoundTripConfig(
		snapshot.config.ExecutionFeeRate(),
		snapshot.config.MinOrderDuration(), snapshot.config.MaxOrderDuration(),
		snapshot.config.MaxCleanupBatchSize(),
	)
}

func assertRoundTripCustodyFromSnapshot(snapshot roundTripSnapshot, state *roundTripState) {
	principal := int64(0)
	for i := 0; i < snapshot.count; i++ {
		principal += snapshot.orders[i].RemainingInput()
	}

	h.Eq(snapshot.ledger.pendingFoo, lo.GetPendingExecutionFeeAmount(roundTripFooPath))
	h.Eq(snapshot.ledger.pendingBar, lo.GetPendingExecutionFeeAmount(roundTripBarPath))
	h.Eq(state.startEscrowFoo+principal, foo.BalanceOf(lo.Address()))
	h.Eq(state.startEscrowBar+snapshot.ledger.pendingBar, bar.BalanceOf(lo.Address()))
}

func assertRoundTripCustody(state *roundTripState, ids []uint64) {
	principal := int64(0)

	for _, id := range ids {
		order := lo.GetOrder(id)
		h.Ok(order != nil, "custody check requires all specified orders to be live")
		principal += order.RemainingInput()
	}

	h.Eq(state.startEscrowFoo+principal, foo.BalanceOf(lo.Address()))
	h.Eq(state.startEscrowBar+lo.GetPendingExecutionFeeAmount(roundTripBarPath), bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(roundTripFooPath))
}

func currentRoundTripLedger() roundTripLedger {
	return roundTripLedger{
		ownerFoo: foo.BalanceOf(roundTripOwner), ownerBar: bar.BalanceOf(roundTripOwner),
		ownerFooAllowance: foo.Allowance(roundTripOwner, lo.Address()),
		ownerBarAllowance: bar.Allowance(roundTripOwner, lo.Address()),
		escrowFoo:         foo.BalanceOf(lo.Address()), escrowBar: bar.BalanceOf(lo.Address()),
		pendingFoo:  lo.GetPendingExecutionFeeAmount(roundTripFooPath),
		pendingBar:  lo.GetPendingExecutionFeeAmount(roundTripBarPath),
		protocolFoo: foo.BalanceOf(roundTripProtocolFee), protocolBar: bar.BalanceOf(roundTripProtocolFee),
		protocolAllowanceFoo: foo.Allowance(lo.Address(), roundTripProtocolFee),
		protocolAllowanceBar: bar.Allowance(lo.Address(), roundTripProtocolFee),
	}
}

func assertRoundTripConfig(feeRate, minDuration, maxDuration, cleanupBatch int64) {
	config := lo.GetConfig()
	h.Eq(feeRate, config.ExecutionFeeRate())
	h.Eq(int64(100), config.MinMakingAmount())
	h.Eq(minDuration, config.MinOrderDuration())
	h.Eq(maxDuration, config.MaxOrderDuration())
	h.Eq(cleanupBatch, config.MaxCleanupBatchSize())
}

func assertRoundTripOrder(id uint64, filled, remaining, gross, fee, rate int64) {
	order := lo.GetOrder(id)
	h.Ok(order != nil, "expected a retained live order")
	h.Eq(filled, order.FilledInput())
	h.Eq(remaining, order.RemainingInput())
	h.Eq(gross, order.GrossOutput())
	h.Eq(fee, order.ExecutionFee())
	h.Eq(rate, order.ExecutionFeeRate())
}

func assertNoRoundTripProtocolAllowances() {
	h.Eq(int64(0), foo.Allowance(lo.Address(), roundTripProtocolFee))
	h.Eq(int64(0), bar.Allowance(lo.Address(), roundTripProtocolFee))
}

// Output:
//     v1 initializer runs: 0
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 10-10800s
//     cleanup : at most 10 orders examined per page
// [SCENARIO] 1. V0 partially fills a long-lived order while ProtocolFee is halted
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #1 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 700 FOO, minimum output 630 BAR
//     debited : 700 FOO from owner
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 700 FOO for 630 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234567920
//     settled : filled 0 FOO, refunded 0 FOO, remaining 700 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1300 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
//
// [SCENARIO] 2. Independent V1 activates over detached orders, config, pending fees, custody and allowances
//     v1 initializer runs: 1
// [INFO] the independent v1 initializer retained the shared persistent store
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 2 global, 2 owner entries
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 700 FOO for 630 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234567920
//     settled : filled 0 FOO, refunded 0 FOO, remaining 700 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1300 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
//
// [SCENARIO] 3. Independent V1 continues the old fee snapshot and creates a new order under changed config
// [INFO] ExecuteOrder #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to owner, input refund 0 FOO
//     total   : filled 600 FOO, pool output 596 BAR, execution fee 2 BAR, remaining 400 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 600 FOO, refunded 0 FOO, remaining 400 FOO
//     output  : gross 596 BAR, execution fee 2 BAR, owner net 594 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1100 FOO, 2 BAR
//     pending : 0 FOO / 2 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #3 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 2100 FOO, 2 BAR
//     pending : 0 FOO / 2 BAR execution fees
// [INFO] ExecuteOrder #3 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 3 BAR
//     owner   : paid 395 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 3 BAR, remaining 600 FOO
//     order   : #3 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 3 BAR, owner net 395 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 1700 FOO, 5 BAR
//     pending : 0 FOO / 5 BAR execution fees
//
// [SCENARIO] 4. V1 cleanup settles an actually expired order without disturbing live custody
// [INFO] CleanupExpiredOrders by cleaner
//     input   : after order #0, requested 99 orders
//     result  : 1 orders refunded, next cursor 2
//     indexes : 2 global, 2 owner entries
//     escrow  : 1000 FOO, 5 BAR
//     pending : 0 FOO / 5 BAR execution fees
// [INFO] batch-limited cleanup refunded only the expired candidate and retained both live orders
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 600 FOO, refunded 0 FOO, remaining 400 FOO
//     output  : gross 596 BAR, execution fee 2 BAR, owner net 594 BAR
//     indexes : 2 global, 2 owner entries
//     order   : #3 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 3 BAR, owner net 395 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1000 FOO, 5 BAR
//     pending : 0 FOO / 5 BAR execution fees
//
// [SCENARIO] 5. V1 adds another short-lived order so cleanup can be exercised after rollback
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 500 FOO, minimum output 450 BAR
//     debited : 500 FOO from owner
//     order   : #4 by owner, FOO -> BAR, OPEN
//     terms   : 500 FOO for 450 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234567955
//     settled : filled 0 FOO, refunded 0 FOO, remaining 500 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 1500 FOO, 5 BAR
//     pending : 0 FOO / 5 BAR execution fees
//
// [SCENARIO] 6. V1 enforces the removed Limit pool for new orders and fills
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-025]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-025]"
//
// [SCENARIO] 6. V0 rollback retains detached v1-era snapshots, configuration and pending custody
//     v1 initializer runs: 1
// [INFO] rollback preserved the stateful implementation data without reinitializing it
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 600 FOO, refunded 0 FOO, remaining 400 FOO
//     output  : gross 596 BAR, execution fee 2 BAR, owner net 594 BAR
//     indexes : 3 global, 3 owner entries
//     order   : #3 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 3 BAR, owner net 395 BAR
//     indexes : 3 global, 3 owner entries
//     order   : #4 by owner, FOO -> BAR, OPEN
//     terms   : 500 FOO for 450 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234567955
//     settled : filled 0 FOO, refunded 0 FOO, remaining 500 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 1500 FOO, 5 BAR
//     pending : 0 FOO / 5 BAR execution fees
//
// [SCENARIO] 7. V0 rollback retains the Limit pool removal for new orders and fills
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-025]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-025]"
//
// [SCENARIO] 7. V0 continues both prior fee snapshots and creates order 5 with the new rate
// [INFO] ExecuteOrder #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to owner, input refund 0 FOO
//     total   : filled 800 FOO, pool output 794 BAR, execution fee 3 BAR, remaining 200 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 800 FOO, refunded 0 FOO, remaining 200 FOO
//     output  : gross 794 BAR, execution fee 3 BAR, owner net 791 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 1300 FOO, 6 BAR
//     pending : 0 FOO / 6 BAR execution fees
// [INFO] ExecuteOrder #3 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to owner, input refund 0 FOO
//     total   : filled 600 FOO, pool output 596 BAR, execution fee 4 BAR, remaining 400 FOO
//     order   : #3 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234571490
//     settled : filled 600 FOO, refunded 0 FOO, remaining 400 FOO
//     output  : gross 596 BAR, execution fee 4 BAR, owner net 592 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 1100 FOO, 7 BAR
//     pending : 0 FOO / 7 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #5 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 20 bps, expires at 1234571525
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 4 global, 4 owner entries
//     escrow  : 2100 FOO, 7 BAR
//     pending : 0 FOO / 7 BAR execution fees
// [INFO] ExecuteOrder #5 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 0 BAR
//     owner   : paid 398 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 0 BAR, remaining 600 FOO
//     order   : #5 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 20 bps, expires at 1234571525
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 0 BAR, owner net 398 BAR
//     indexes : 4 global, 4 owner entries
//     escrow  : 1700 FOO, 7 BAR
//     pending : 0 FOO / 7 BAR execution fees
//
// [SCENARIO] 8. V0 cleanup refunds only the expired v1-created order and retains live orders
// [INFO] CleanupExpiredOrders by cleaner
//     input   : after order #3, requested 99 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 3 global, 3 owner entries
//     escrow  : 1200 FOO, 7 BAR
//     pending : 0 FOO / 7 BAR execution fees
// [INFO] rollback-era cleanup refunded only the expired order and preserved three unrelated live orders
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 800 FOO, refunded 0 FOO, remaining 200 FOO
//     output  : gross 794 BAR, execution fee 3 BAR, owner net 791 BAR
//     indexes : 3 global, 3 owner entries
//     order   : #3 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 80 bps, expires at 1234571490
//     settled : filled 600 FOO, refunded 0 FOO, remaining 400 FOO
//     output  : gross 596 BAR, execution fee 4 BAR, owner net 592 BAR
//     indexes : 3 global, 3 owner entries
//     order   : #5 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 20 bps, expires at 1234571525
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 0 BAR, owner net 398 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 1200 FOO, 7 BAR
//     pending : 0 FOO / 7 BAR execution fees
//
// [SCENARIO] 9. A post-rollback fill forwards every pending fee exactly once
// [INFO] ExecuteOrder #5 by keeper
//     input   : cap 600 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 600 FOO, pool output 598 BAR, execution fee 1 BAR
//     owner   : paid 597 BAR to owner, input refund 0 FOO
//     total   : filled 1000 FOO, pool output 996 BAR, execution fee 1 BAR, remaining 0 FOO
//     order   : #5 removed
//     indexes : 2 global, 2 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] the new fill forwarded both retained pending fees and its own incremental fee
//
// [SCENARIO] 10. Final fills settle exact cumulative outputs, fees, indexes, allowances and custody
// [INFO] ExecuteOrder #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to owner, input refund 0 FOO
//     total   : filled 1000 FOO, pool output 992 BAR, execution fee 4 BAR, remaining 0 FOO
//     order   : #1 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 400 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #3 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 3 BAR
//     owner   : paid 395 BAR to owner, input refund 0 FOO
//     total   : filled 1000 FOO, pool output 994 BAR, execution fee 7 BAR, remaining 0 FOO
//     order   : #3 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] cumulative order fees were forwarded once without charging pending fees to owners again
//     ProtocolFee BAR delta: 12
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 11. Removing the Limit pool does not prevent cancellation or refund
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from owner
//     order   : #6 by owner, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 20 bps, expires at 1234571560
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
