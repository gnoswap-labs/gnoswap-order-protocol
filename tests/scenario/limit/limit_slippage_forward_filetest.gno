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
	position "gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr       = testutils.TestAddress("slippage-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("slippage-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	devopsAddr      = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee500,
		-50000,
		50000,
		"10000000",
		"10000000",
		"0",
		"0",
		time.Now().Unix()+3600,
		aliceAddr,
		"",
	)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] 1. Create a forward order with a slippage-adjusted owner minimum")

	forwardRouteArr := fooPath + ":" + barPath + ":500"

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bar.Approve(cross(cur), lo.Address(), maxApprove)

	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	devopsBarBefore := bar.BalanceOf(devopsAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingBarBefore := feeAccruedByProtocolFee(barPath)
	barEscrowBefore := bar.BalanceOf(lo.Address())
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	slippageOrderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		10000, 9500, 100, time.Now().Unix()+86400,
	)
	h.Eq(uint64(1), slippageOrderID)
	h.Eq(aliceFooBefore-10000, foo.BalanceOf(aliceAddr))

	order := lo.GetOrder(slippageOrderID)
	h.Eq(int64(10000), order.MakingAmount())
	h.Eq(int64(9500), order.TakingAmount())
	h.Eq(int64(100), order.SlippageBps())
	h.Eq(fooPath, order.TokenIn())
	h.Eq(barPath, order.TokenOut())
	slippageOrderSnapshot := *order
	h.Eq(plimit.OrderStatusOpen, slippageOrderSnapshot.Status(time.Now().Unix()))
	h.Info("forward slippage order created", "order_id", slippageOrderID, "input_token", fooPath, "output_token", barPath, "making_amount", order.MakingAmount(), "taking_amount", order.TakingAmount(), "slippage_bps", order.SlippageBps(), "minimum_owner_net", order.TakingAmount()*(10000-order.SlippageBps())/10000, "execution_fee_rate_bps", order.ExecutionFeeRate(), "owner_input_debit", aliceFooBefore-foo.BalanceOf(aliceAddr), "input_escrow", foo.BalanceOf(lo.Address()), "remaining_input", order.RemainingInput())
	h.PrintOrder(slippageOrderID)
	h.PrintConfig()
	h.PrintEscrow()
	testing.SetRealm(keeperRealm)
	println("[SCENARIO] 2. Execute the full input and verify net output after the fee")

	actualInput, routerNetOutput := lo.ExecuteOrder(cross(cur), slippageOrderID, 10000, forwardRouteArr, "100")
	h.Eq(int64(10000), actualInput)

	fee := h.FeeFor(routerNetOutput, slippageOrderSnapshot.ExecutionFeeRate())
	h.Ok(routerNetOutput-fee >= 9405, "owner must receive the 9,405 slippage-adjusted minimum after execution fee")
	h.Eq(aliceBarBefore+routerNetOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Ok(bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore >= fee, "protocol_fee must receive the Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(barPath)-protocolFeeAccountingBarBefore >= fee, "protocol_fee must account for the Limit execution fee")
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(aliceFooBefore-10000, foo.BalanceOf(aliceAddr))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Info("forward slippage full fill", "order_id", slippageOrderID, "input", actualInput, "gross_output", routerNetOutput, "execution_fee", fee, "owner_net", bar.BalanceOf(aliceAddr)-aliceBarBefore, "minimum_owner_net", slippageOrderSnapshot.TakingAmount()*(10000-slippageOrderSnapshot.SlippageBps())/10000, "fee_rate_bps", slippageOrderSnapshot.ExecutionFeeRate(), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size(), "input_escrow", foo.BalanceOf(lo.Address()), "output_escrow", bar.BalanceOf(lo.Address()))
	h.PrintOrder(slippageOrderID)
	h.PrintEscrow()

	h.Eq(int64(15), slippageOrderSnapshot.ExecutionFeeRate())
	h.Eq(int64(10000), slippageOrderSnapshot.RemainingInput())
	h.Eq(int64(0), slippageOrderSnapshot.FilledInput())
	h.Eq(true, lo.GetOrder(slippageOrderID) == nil)
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(false, orders.Has(plimit.OrderKey(slippageOrderID)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, slippageOrderID)))
}

func feeAccruedByProtocolFee(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

// Output:
// [SCENARIO] 1. Create a forward order with a slippage-adjusted owner minimum
// [INFO] forward slippage order created order_id=1 input_token=gno.land/r/onbloc/foo.FOO output_token=gno.land/r/onbloc/bar.BAR making_amount=10000 taking_amount=9500 slippage_bps=100 minimum_owner_net=9405 execution_fee_rate_bps=15 owner_input_debit=10000 input_escrow=10000 remaining_input=10000
// [INFO] order id=1 owner=g1wdkxjursv9nk2ttpd35kxe2lta047h6ltx03yd pair=FOO>BAR status=OPEN making=10000 taking=9500 slippageBps=100 executionFeeRate=15 expiresAt=1234654290 filled=0 refunded=0 remaining=10000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] escrow FOO=10000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Execute the full input and verify net output after the fee
// [INFO] forward slippage full fill order_id=1 input=10000 gross_output=9971 execution_fee=14 owner_net=9957 minimum_owner_net=9405 fee_rate_bps=15 live_global_index=0 live_owner_index=0 input_escrow=0 output_escrow=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
