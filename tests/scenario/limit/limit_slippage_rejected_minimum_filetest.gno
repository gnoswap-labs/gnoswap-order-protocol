// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	slippageRejectFeeTier uint32 = 500
	slippageRejectApprove int64  = 9223372036854775806
	slippageRejectAmount  int64  = 10000
)

var (
	slippageRejectAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	slippageRejectAdminRealm  = testing.NewUserRealm(slippageRejectAdminAddr)
	slippageRejectPoolAddr    = access.MustGetAddress(prbac.ROLE_POOL.String())
	slippageRejectRouterAddr  = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	slippageRejectOwnerAddr   = testutils.TestAddress("slippage-alice")
	slippageRejectOwnerRealm  = testing.NewUserRealm(slippageRejectOwnerAddr)
	slippageRejectBobAddr     = testutils.TestAddress("slippage-bob")
	slippageRejectBobRealm    = testing.NewUserRealm(slippageRejectBobAddr)
	slippageRejectKeeperAddr  = testutils.TestAddress("slippage-keeper")
	slippageRejectKeeperRealm = testing.NewUserRealm(slippageRejectKeeperAddr)
	slippageRejectFooPath     = "gno.land/r/onbloc/foo.FOO"
	slippageRejectBarPath     = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(slippageRejectAdminRealm)
	h.CreatePool(0, cur, slippageRejectFeeTier)
	h.Fund(0, cur, slippageRejectFooPath, slippageRejectOwnerAddr, 5_000_000_000)
	h.Fund(0, cur, slippageRejectBarPath, slippageRejectOwnerAddr, 5_000_000_000)
	testing.SetRealm(slippageRejectOwnerRealm)
	foo.Approve(cross(cur), slippageRejectPoolAddr, slippageRejectApprove)
	bar.Approve(cross(cur), slippageRejectPoolAddr, slippageRejectApprove)
	position.Mint(
		cross(cur), slippageRejectBarPath, slippageRejectFooPath, slippageRejectFeeTier,
		-50000, 50000, "10000000", "10000000", "0", "0",
		time.Now().Unix()+3600, slippageRejectOwnerAddr, "",
	)
	testing.SetRealm(slippageRejectAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, slippageRejectKeeperAddr)

	forwardRouteArr := slippageRejectFooPath + ":" + slippageRejectBarPath + ":500"

	testing.SetRealm(slippageRejectOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), slippageRejectApprove)
	ownerFooBefore := foo.BalanceOf(slippageRejectOwnerAddr)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	println("[SCENARIO] 1. Create a forward order with a 9500 minimum and no slippage tolerance")
	orderID := lo.CreateOrder(
		cross(cur), slippageRejectFooPath, slippageRejectBarPath,
		slippageRejectAmount, 9500, 0, time.Now().Unix()+86400,
	)
	h.Eq(uint64(1), orderID)
	h.Eq(ownerFooBefore-slippageRejectAmount, foo.BalanceOf(slippageRejectOwnerAddr))

	order := lo.GetOrder(orderID)
	h.Eq(int64(slippageRejectAmount), order.MakingAmount())
	h.Eq(int64(9500), order.TakingAmount())
	h.Eq(int64(0), order.SlippageBps())
	h.Eq(plimit.OrderStatusOpen, order.Status(time.Now().Unix()))
	h.Eq(int64(slippageRejectAmount), order.RemainingInput())
	h.Eq(fooEscrowBefore+slippageRejectAmount, foo.BalanceOf(lo.Address()))
	h.Info("exact-input Limit order created", "order_id", orderID, "making_amount", order.MakingAmount(), "taking_amount", order.TakingAmount(), "slippage_bps", order.SlippageBps(), "owner_input_debit", ownerFooBefore-foo.BalanceOf(slippageRejectOwnerAddr), "input_escrow", foo.BalanceOf(lo.Address())-fooEscrowBefore, "remaining_input", order.RemainingInput())
	h.PrintOrder(orderID)
	h.PrintConfig()
	h.PrintEscrow()

	println("[SCENARIO] 2. A separate exact-input swap moves the pool before the keeper fill")
	testing.SetRealm(slippageRejectAdminRealm)
	h.Fund(0, cur, slippageRejectFooPath, slippageRejectBobAddr, 5_000_000_000)
	testing.SetRealm(slippageRejectBobRealm)
	foo.Approve(cross(cur), slippageRejectRouterAddr, slippageRejectApprove)
	bobFooBeforeSwap := foo.BalanceOf(slippageRejectBobAddr)
	bobBarBeforeSwap := bar.BalanceOf(slippageRejectBobAddr)
	router.ExactInSingleSwapRoute(
		cross(cur),
		slippageRejectFooPath,
		slippageRejectBarPath,
		"5000000",
		forwardRouteArr,
		"1",
		"0",
		time.Now().Unix()+300,
		"",
	)

	h.Eq(slippageRejectAmount, lo.GetOrder(orderID).RemainingInput())
	h.Eq(fooEscrowBefore+slippageRejectAmount, foo.BalanceOf(lo.Address()))
	h.Eq(ownerFooBefore-slippageRejectAmount, foo.BalanceOf(slippageRejectOwnerAddr))
	h.Info("external swap shifted the route output", "swap_input", bobFooBeforeSwap-foo.BalanceOf(slippageRejectBobAddr), "swap_output", bar.BalanceOf(slippageRejectBobAddr)-bobBarBeforeSwap, "order_id", orderID, "order_minimum_output", lo.GetOrder(orderID).TakingAmount(), "remaining_input", lo.GetOrder(orderID).RemainingInput(), "input_escrow", foo.BalanceOf(lo.Address())-fooEscrowBefore)

	// revive catches the Router minimum-output abort but does not roll back VM state;
	println("[SCENARIO] 3. The full-input Limit attempt is rejected by the Router minimum output")
	// transaction-layer escrow/order/refund rollback is covered by the node lifecycle.
	testing.SetRealm(slippageRejectKeeperRealm)
	h.Aborts(0, cur, "[GNOSWAP-ROUTER-001]", func() {
		lo.ExecuteOrder(cross(cur), orderID, slippageRejectAmount, forwardRouteArr, "100")
	})
	h.Info("Router minimum-output rejection captured in revive", "order_id", orderID, "requested_input", slippageRejectAmount, "owner_input_debit_after_abort", ownerFooBefore-foo.BalanceOf(slippageRejectOwnerAddr), "input_escrow_after_abort", foo.BalanceOf(lo.Address())-fooEscrowBefore, "live_global_index_after_abort", lo.GetOrders().Size(), "live_owner_index_after_abort", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Create a forward order with a 9500 minimum and no slippage tolerance
// [INFO] exact-input Limit order created order_id=1 making_amount=10000 taking_amount=9500 slippage_bps=0 owner_input_debit=10000 input_escrow=10000 remaining_input=10000
// [INFO] order id=1 owner=g1wdkxjursv9nk2ttpd35kxe2lta047h6ltx03yd pair=FOO>BAR status=OPEN making=10000 taking=9500 slippageBps=0 executionFeeRate=15 expiresAt=1234654290 filled=0 refunded=0 remaining=10000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] escrow FOO=10000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. A separate exact-input swap moves the pool before the keeper fill
// [INFO] external swap shifted the route output swap_input=5000000 swap_output=3420801 order_id=1 order_minimum_output=9500 remaining_input=10000 input_escrow=10000
// [SCENARIO] 3. The full-input Limit attempt is rejected by the Router minimum output
// [EXPECT] abort contains="[GNOSWAP-ROUTER-001]"
// [INFO] Router minimum-output rejection captured in revive order_id=1 requested_input=10000 owner_input_debit_after_abort=10000 input_escrow_after_abort=0 live_global_index_after_abort=1 live_owner_index_after_abort=1
// [INFO] order id=1 owner=g1wdkxjursv9nk2ttpd35kxe2lta047h6ltx03yd pair=FOO>BAR status=OPEN making=10000 taking=9500 slippageBps=0 executionFeeRate=15 expiresAt=1234654290 filled=0 refunded=0 remaining=10000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
