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

	println("[SCENARIO] Factory-token reverse order partial fill refunds only unfilled input")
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
	println("[INFO] factory-token reverse order:", reverseOrderID, "input debit", outputBalanceBefore-outputToken.BalanceOf(ownerAddr), "input escrow", outputToken.BalanceOf(lo.Address())-outputEscrowBefore)

	ownerOutputBeforeFill := inputToken.BalanceOf(ownerAddr)
	devopsOutputBeforeFill := inputToken.BalanceOf(devopsAddr)
	keeperOutputBeforeFill := inputToken.BalanceOf(keeperAddr)
	protocolFeeOutputBeforeFill := inputToken.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingBeforeFill := factoryReverseFeeAccrued(inputKey)
	reverseRouteArr := outputKey + ":" + inputKey + ":500"

	testing.SetRealm(keeperRealm)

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
	println("[INFO] reverse fill: input", actualInput, "gross output", routerOutput, "execution fee", fee, "owner net", inputToken.BalanceOf(ownerAddr)-ownerOutputBeforeFill, "remaining", order.RemainingInput())

	testing.SetRealm(ownerRealm)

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
	println("[RESULT] reverse partial-fill refund:", refundIn, "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input/output escrow:", inputToken.BalanceOf(lo.Address()), outputToken.BalanceOf(lo.Address()), "owner output net:", inputToken.BalanceOf(ownerAddr)-ownerOutputBeforeFill)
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
// [SCENARIO] Factory-token reverse order partial fill refunds only unfilled input
// [INFO] factory-token reverse order: 1 input debit 1000 input escrow 1000
// [INFO] reverse fill: input 300 gross output 298 execution fee 1 owner net 297 remaining 700
// [RESULT] reverse partial-fill refund: 700 live indexes: 0 0 input/output escrow: 0 0 owner output net: 297
