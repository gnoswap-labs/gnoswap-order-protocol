// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/p/nt/grc20/v0"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	factoryReverseFeeTier          uint32 = 500
	factoryReverseMaxApprove       int64  = 9223372036854775806
	factoryReverseInput            int64  = 1000
	factoryReverseFill             int64  = 300
	factoryReverseExecutionFeeRate int64  = 50
)

func main(cur realm) {
	adminAddr := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm := testing.NewUserRealm(adminAddr)
	ownerAddr := testutils.TestAddress("factory-owner")
	ownerRealm := testing.NewUserRealm(ownerAddr)
	keeperAddr := testutils.TestAddress("factory-keeper")
	keeperRealm := testing.NewUserRealm(keeperAddr)
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	routerAddr := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	devopsAddr := access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())

	inputToken, inputLedger := grc20.NewToken("Limit Order Alpha", "LOALPHA", 6, 0, cur)
	inputKey := grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger := grc20.NewToken("Limit Order Beta", "LOBETA", 6, 1, cur)
	outputKey := grc20reg.Register(cross(cur), outputToken, "")

	h.Eq("gno.land/r/demo/main.LOALPHA", inputKey)
	h.Eq("gno.land/r/demo/main.LOBETA", outputKey)
	h.Eq(false, inputKey == outputKey)
	factoryReverseMustMint(inputLedger, ownerAddr, 30_000_000)
	factoryReverseMustMint(outputLedger, ownerAddr, 30_000_000)

	println("[SCENARIO] 1. Create a reverse factory-token order with escrow in its input token")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), factoryReverseExecutionFeeRate)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), inputKey, outputKey, factoryReverseFeeTier, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	testing.SetRealm(ownerRealm)
	factoryReverseApprove(cross(cur), inputLedger, poolAddr, factoryReverseMaxApprove)
	factoryReverseApprove(cross(cur), outputLedger, poolAddr, factoryReverseMaxApprove)
	position.Mint(
		cross(cur), inputKey, outputKey, factoryReverseFeeTier, -10000, 10000,
		"10000000", "10000000", "0", "0", time.Now().Unix()+3600, ownerAddr, "",
	)

	testing.SetRealm(ownerRealm)
	factoryReverseApprove(cross(cur), inputLedger, lo.Address(), factoryReverseInput)
	factoryReverseApprove(cross(cur), outputLedger, lo.Address(), factoryReverseInput)

	inputBalanceBefore := inputToken.BalanceOf(ownerAddr)
	outputBalanceBefore := outputToken.BalanceOf(ownerAddr)
	inputEscrowBefore := inputToken.BalanceOf(lo.Address())
	outputEscrowBefore := outputToken.BalanceOf(lo.Address())
	reverseOrderID := lo.CreateOrder(
		cross(cur), outputKey, inputKey,
		factoryReverseInput, 900, 0, time.Now().Unix()+86400,
	)
	h.Eq(uint64(1), reverseOrderID)
	h.Eq(outputBalanceBefore-factoryReverseInput, outputToken.BalanceOf(ownerAddr))
	h.Eq(inputBalanceBefore, inputToken.BalanceOf(ownerAddr))
	h.Eq(outputEscrowBefore+factoryReverseInput, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	h.Eq(int64(0), outputToken.Allowance(ownerAddr, lo.Address()))
	h.Eq(factoryReverseInput, inputToken.Allowance(ownerAddr, lo.Address()))
	h.Eq(outputKey, lo.GetOrder(reverseOrderID).TokenIn())
	h.Eq(inputKey, lo.GetOrder(reverseOrderID).TokenOut())
	h.Info("factory-token reverse order created", "order_id", reverseOrderID, "input_token", outputKey, "output_token", inputKey, "making_amount", lo.GetOrder(reverseOrderID).MakingAmount(), "minimum_output", lo.GetOrder(reverseOrderID).TakingAmount(), "owner_input_debit", outputBalanceBefore-outputToken.BalanceOf(ownerAddr), "input_escrow", outputToken.BalanceOf(lo.Address())-outputEscrowBefore, "remaining_input", lo.GetOrder(reverseOrderID).RemainingInput(), "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(reverseOrderID)

	ownerOutputBeforeFill := inputToken.BalanceOf(ownerAddr)
	devopsOutputBeforeFill := inputToken.BalanceOf(devopsAddr)
	keeperOutputBeforeFill := inputToken.BalanceOf(keeperAddr)
	protocolFeeOutputBeforeFill := inputToken.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingBeforeFill := factoryReverseFeeAccrued(inputKey)
	reverseRouteArr := outputKey + ":" + inputKey + ":500"

	testing.SetRealm(keeperRealm)

	println("[SCENARIO] 2. Keeper fills part of the reverse order and sends the output-token fee")

	actualInput, routerOutput := lo.ExecuteOrder(cross(cur), reverseOrderID, factoryReverseFill, reverseRouteArr, "100")
	h.Eq(factoryReverseFill, actualInput)

	fee := h.FeeFor(routerOutput, lo.GetOrder(reverseOrderID).ExecutionFeeRate())
	h.Eq(ownerOutputBeforeFill+routerOutput-fee, inputToken.BalanceOf(ownerAddr))
	h.Eq(devopsOutputBeforeFill, inputToken.BalanceOf(devopsAddr))
	h.Eq(keeperOutputBeforeFill, inputToken.BalanceOf(keeperAddr))
	h.Ok(inputToken.BalanceOf(protocolFeeAddr)-protocolFeeOutputBeforeFill >= fee, "protocol_fee must receive the reverse Limit execution fee")
	h.Ok(factoryReverseFeeAccrued(inputKey)-protocolFeeAccountingBeforeFill >= fee, "protocol_fee must account for the reverse Limit execution fee")
	h.Eq(int64(0), inputToken.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(inputKey))

	protocolFeeOutputAfterFill := inputToken.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingAfterFill := factoryReverseFeeAccrued(inputKey)

	h.Eq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	h.Eq(outputEscrowBefore+factoryReverseInput-factoryReverseFill, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputBalanceBefore-factoryReverseInput, outputToken.BalanceOf(ownerAddr))

	order := lo.GetOrder(reverseOrderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
	h.Eq(factoryReverseFill, order.FilledInput())
	h.Eq(factoryReverseInput-factoryReverseFill, order.RemainingInput())
	h.Eq(routerOutput, order.GrossOutput())
	h.Eq(fee, order.ExecutionFee())
	orderSnapshot := *order
	h.Info("factory-token reverse fill", "order_id", reverseOrderID, "input", actualInput, "gross_output", routerOutput, "execution_fee", fee, "owner_net", inputToken.BalanceOf(ownerAddr)-ownerOutputBeforeFill, "remaining_input", order.RemainingInput(), "input_escrow", outputToken.BalanceOf(lo.Address())-outputEscrowBefore, "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(reverseOrderID)

	testing.SetRealm(ownerRealm)
	println("[SCENARIO] 3. Owner cancellation refunds only the unfilled reverse-order input")

	refundIn := lo.CancelOrder(cross(cur), reverseOrderID)
	h.Eq(factoryReverseInput-factoryReverseFill, refundIn)
	h.Eq(outputBalanceBefore-factoryReverseFill, outputToken.BalanceOf(ownerAddr))
	h.Eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	h.Eq(ownerOutputBeforeFill+routerOutput-fee, inputToken.BalanceOf(ownerAddr))
	h.Eq(devopsOutputBeforeFill, inputToken.BalanceOf(devopsAddr))
	h.Eq(protocolFeeOutputAfterFill, inputToken.BalanceOf(protocolFeeAddr))
	h.Eq(protocolFeeAccountingAfterFill, factoryReverseFeeAccrued(inputKey))
	h.Eq(factoryReverseFill, orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(factoryReverseInput-factoryReverseFill, orderSnapshot.RemainingInput())
	h.Eq(routerOutput, orderSnapshot.GrossOutput())
	h.Eq(fee, orderSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(reverseOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(reverseOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, reverseOrderID)))
	h.Info("factory-token reverse cancellation", "order_id", reverseOrderID, "refund", refundIn, "owner_input_debit_total", outputBalanceBefore-outputToken.BalanceOf(ownerAddr), "owner_output_net", inputToken.BalanceOf(ownerAddr)-inputBalanceBefore, "input_escrow", outputToken.BalanceOf(lo.Address())-outputEscrowBefore, "output_escrow", inputToken.BalanceOf(lo.Address())-inputEscrowBefore, "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(reverseOrderID)
}

func factoryReverseMustMint(ledger *grc20.PrivateLedger, owner address, amount int64) {
	if err := ledger.Mint(owner, amount); err != nil {
		panic(err.Error())
	}
}

func factoryReverseApprove(cur realm, ledger *grc20.PrivateLedger, spender address, amount int64) {
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err.Error())
	}
}

func factoryReverseFeeAccrued(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

// Output:
// [SCENARIO] 1. Create a reverse factory-token order with escrow in its input token
// [INFO] factory-token reverse order created order_id=1 input_token=gno.land/r/demo/main.LOBETA output_token=gno.land/r/demo/main.LOALPHA making_amount=1000 minimum_output=900 owner_input_debit=1000 input_escrow=1000 remaining_input=1000 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1veskxar0wfuj6mmhdejhyh6lta047h6ljrj29y pair=LOBETA>LOALPHA status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [SCENARIO] 2. Keeper fills part of the reverse order and sends the output-token fee
// [INFO] factory-token reverse fill order_id=1 input=300 gross_output=298 execution_fee=1 owner_net=297 remaining_input=700 input_escrow=700 global_index=1 owner_index=1
// [INFO] order id=1 owner=g1veskxar0wfuj6mmhdejhyh6lta047h6ljrj29y pair=LOBETA>LOALPHA status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234654290 filled=300 refunded=0 remaining=700 gross=298 executionFee=1 ownerNet=297 globalIndex=1 ownerIndex=1
// [SCENARIO] 3. Owner cancellation refunds only the unfilled reverse-order input
// [INFO] factory-token reverse cancellation order_id=1 refund=700 owner_input_debit_total=300 owner_output_net=297 input_escrow=0 output_escrow=0 global_index=0 owner_index=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
