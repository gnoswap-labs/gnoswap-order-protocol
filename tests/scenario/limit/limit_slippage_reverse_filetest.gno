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
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	slippageReverseFeeTier uint32 = 500
	slippageReverseApprove int64  = 9223372036854775806
)

var (
	slippageReverseAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	slippageReverseAdminRealm  = testing.NewUserRealm(slippageReverseAdminAddr)
	slippageReversePoolAddr    = access.MustGetAddress(prbac.ROLE_POOL.String())
	slippageReverseOwnerAddr   = testutils.TestAddress("slippage-alice")
	slippageReverseOwnerRealm  = testing.NewUserRealm(slippageReverseOwnerAddr)
	slippageReverseKeeperAddr  = testutils.TestAddress("slippage-keeper")
	slippageReverseKeeperRealm = testing.NewUserRealm(slippageReverseKeeperAddr)
	slippageReverseDevopsAddr  = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	slippageReverseFeeAddr     = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	slippageReverseFooPath     = "gno.land/r/onbloc/foo.FOO"
	slippageReverseBarPath     = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(slippageReverseAdminRealm)
	h.CreatePool(0, cur, slippageReverseFeeTier)
	h.Fund(0, cur, slippageReverseFooPath, slippageReverseOwnerAddr, 5_000_000_000)
	h.Fund(0, cur, slippageReverseBarPath, slippageReverseOwnerAddr, 5_000_000_000)
	testing.SetRealm(slippageReverseOwnerRealm)
	foo.Approve(cross(cur), slippageReversePoolAddr, slippageReverseApprove)
	bar.Approve(cross(cur), slippageReversePoolAddr, slippageReverseApprove)
	position.Mint(
		cross(cur), slippageReverseBarPath, slippageReverseFooPath, slippageReverseFeeTier,
		-50000, 50000, "10000000", "10000000", "0", "0",
		time.Now().Unix()+3600, slippageReverseOwnerAddr, "",
	)
	testing.SetRealm(slippageReverseAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, slippageReverseKeeperAddr)
	println("[SCENARIO] 1. Create a reverse-direction order with a slippage-adjusted owner minimum")

	testing.SetRealm(slippageReverseOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), slippageReverseApprove)
	bar.Approve(cross(cur), lo.Address(), slippageReverseApprove)

	ownerFooBefore := foo.BalanceOf(slippageReverseOwnerAddr)
	ownerBarBefore := bar.BalanceOf(slippageReverseOwnerAddr)
	devopsFooBefore := foo.BalanceOf(slippageReverseDevopsAddr)
	keeperFooBefore := foo.BalanceOf(slippageReverseKeeperAddr)
	barEscrowBefore := bar.BalanceOf(lo.Address())
	protocolFeeFooBefore := foo.BalanceOf(slippageReverseFeeAddr)
	protocolFeeAccountingFooBefore := slippageReverseFeeAccrued(slippageReverseFooPath)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	reverseOrderID := lo.CreateOrder(
		cross(cur), slippageReverseBarPath, slippageReverseFooPath,
		1000, 900, 100, time.Now().Unix()+86400,
	)
	reverseOrderSnapshot := *lo.GetOrder(reverseOrderID)
	h.Eq(plimit.OrderStatusOpen, reverseOrderSnapshot.Status(time.Now().Unix()))
	h.Eq(uint64(1), reverseOrderID)
	h.Eq(ownerBarBefore-1000, bar.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(ownerFooBefore, foo.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(barEscrowBefore+1000, bar.BalanceOf(lo.Address()))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))

	h.Info("reverse slippage order created", "order_id", reverseOrderID, "input_token", slippageReverseBarPath, "output_token", slippageReverseFooPath, "making_amount", reverseOrderSnapshot.MakingAmount(), "taking_amount", reverseOrderSnapshot.TakingAmount(), "slippage_bps", reverseOrderSnapshot.SlippageBps(), "minimum_owner_net", reverseOrderSnapshot.TakingAmount()*(10000-reverseOrderSnapshot.SlippageBps())/10000, "execution_fee_rate_bps", reverseOrderSnapshot.ExecutionFeeRate(), "owner_input_debit", ownerBarBefore-bar.BalanceOf(slippageReverseOwnerAddr), "input_escrow", bar.BalanceOf(lo.Address()), "remaining_input", reverseOrderSnapshot.RemainingInput())
	h.PrintOrder(reverseOrderID)
	h.PrintConfig()
	h.PrintEscrow()

	reverseRouteArr := slippageReverseBarPath + ":" + slippageReverseFooPath + ":500"

	println("[SCENARIO] 2. Execute the full reverse-direction input and verify net output after the fee")
	testing.SetRealm(slippageReverseKeeperRealm)

	reverseInput, reverseRouterOutput := lo.ExecuteOrder(cross(cur), reverseOrderID, 1000, reverseRouteArr, "100")
	h.Eq(int64(1000), reverseInput)

	reverseFee := h.FeeFor(reverseRouterOutput, reverseOrderSnapshot.ExecutionFeeRate())
	reverseOwnerNet := reverseRouterOutput - reverseFee
	h.Ok(reverseOwnerNet >= 891, "reverse-direction owner output must meet the 891 slippage-adjusted minimum")
	h.Eq(ownerFooBefore+reverseOwnerNet, foo.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(ownerBarBefore-1000, bar.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(devopsFooBefore, foo.BalanceOf(slippageReverseDevopsAddr))
	h.Eq(keeperFooBefore, foo.BalanceOf(slippageReverseKeeperAddr))
	h.Ok(foo.BalanceOf(slippageReverseFeeAddr)-protocolFeeFooBefore >= reverseFee, "protocol_fee must receive the reverse Limit execution fee")
	h.Ok(slippageReverseFeeAccrued(slippageReverseFooPath)-protocolFeeAccountingFooBefore >= reverseFee, "protocol_fee must account for the reverse Limit execution fee")
	h.Eq(int64(0), foo.Allowance(lo.Address(), slippageReverseFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(slippageReverseFooPath))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(15), reverseOrderSnapshot.ExecutionFeeRate())
	h.Eq(int64(1000), reverseOrderSnapshot.RemainingInput())
	h.Eq(int64(0), reverseOrderSnapshot.FilledInput())
	h.Eq(true, lo.GetOrder(reverseOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(reverseOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(slippageReverseOwnerAddr, reverseOrderID)))
	h.Info("reverse slippage full fill", "order_id", reverseOrderID, "input", reverseInput, "gross_output", reverseRouterOutput, "execution_fee", reverseFee, "owner_net", foo.BalanceOf(slippageReverseOwnerAddr)-ownerFooBefore, "minimum_owner_net", reverseOrderSnapshot.TakingAmount()*(10000-reverseOrderSnapshot.SlippageBps())/10000, "fee_rate_bps", reverseOrderSnapshot.ExecutionFeeRate(), "protocol_fee_delta", foo.BalanceOf(slippageReverseFeeAddr)-protocolFeeFooBefore, "input_escrow", bar.BalanceOf(lo.Address()), "output_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(reverseOrderID)
	h.PrintEscrow()
}

func slippageReverseFeeAccrued(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

// Output:
// [SCENARIO] 1. Create a reverse-direction order with a slippage-adjusted owner minimum
// [INFO] reverse slippage order created order_id=1 input_token=gno.land/r/onbloc/bar.BAR output_token=gno.land/r/onbloc/foo.FOO making_amount=1000 taking_amount=900 slippage_bps=100 minimum_owner_net=891 execution_fee_rate_bps=15 owner_input_debit=1000 input_escrow=1000 remaining_input=1000
// [INFO] order id=1 owner=g1wdkxjursv9nk2ttpd35kxe2lta047h6ltx03yd pair=BAR>FOO status=OPEN making=1000 taking=900 slippageBps=100 executionFeeRate=15 expiresAt=1234654290 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] escrow FOO=0 BAR=1000 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Execute the full reverse-direction input and verify net output after the fee
// [INFO] reverse slippage full fill order_id=1 input=1000 gross_output=997 execution_fee=1 owner_net=996 minimum_owner_net=891 fee_rate_bps=15 protocol_fee_delta=2 input_escrow=0 output_escrow=0 live_global_index=0 live_owner_index=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
