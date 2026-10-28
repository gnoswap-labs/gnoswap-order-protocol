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
	position "gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

func main(cur realm) {
	adminAddr := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm := testing.NewUserRealm(adminAddr)
	aliceAddr := testutils.TestAddress("factory-owner")
	aliceRealm := testing.NewUserRealm(aliceAddr)
	keeperAddr := testutils.TestAddress("factory-keeper")
	keeperRealm := testing.NewUserRealm(keeperAddr)
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	routerAddr := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	devopsAddr := access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())

	println("[SCENARIO] Factory-token forward partial fill and cancellation refund")

	inputToken, inputLedger := grc20.NewToken("Limit Order Alpha", "LOALPHA", 6, 0, cur)
	inputTokenKey := grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger := grc20.NewToken("Limit Order Beta", "LOBETA", 6, 1, cur)
	outputTokenKey := grc20reg.Register(cross(cur), outputToken, "")

	h.Eq("gno.land/r/demo/main.LOALPHA", inputTokenKey)
	h.Eq("gno.land/r/demo/main.LOBETA", outputTokenKey)
	h.Ok(inputTokenKey != outputTokenKey, "factory tokens must have distinct registered paths")
	mustMint(inputLedger, aliceAddr, 30_000_000)
	mustMint(outputLedger, aliceAddr, 30_000_000)

	timeout := time.Now().Unix() + 3600
	orderExpiry := time.Now().Unix() + 86400

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), inputTokenKey, outputTokenKey, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())

	testing.SetRealm(aliceRealm)
	approveFactoryToken(cross(cur), inputLedger, poolAddr, maxApprove)
	approveFactoryToken(cross(cur), outputLedger, poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		inputTokenKey,
		outputTokenKey,
		fee500,
		-10000,
		10000,
		"10000000",
		"10000000",
		"0",
		"0",
		timeout,
		aliceAddr,
		"",
	)

	approveFactoryToken(cross(cur), inputLedger, lo.Address(), 1000)
	approveFactoryToken(cross(cur), outputLedger, lo.Address(), 1000)

	inputBalanceBefore := inputToken.BalanceOf(aliceAddr)
	outputBalanceBefore := outputToken.BalanceOf(aliceAddr)
	inputEscrowBefore := inputToken.BalanceOf(lo.Address())
	outputEscrowBefore := outputToken.BalanceOf(lo.Address())

	forwardOrderID := lo.CreateOrder(
		cross(cur), inputTokenKey, outputTokenKey,
		1000, 900, 0, orderExpiry,
	)
	h.Eq(uint64(1), forwardOrderID)
	h.Eq(inputBalanceBefore-1000, inputToken.BalanceOf(aliceAddr))
	h.Eq(outputBalanceBefore, outputToken.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore+1000, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	h.Eq(int64(0), inputToken.Allowance(aliceAddr, lo.Address()))
	h.Eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))
	h.Eq(inputTokenKey, lo.GetOrder(forwardOrderID).TokenIn())
	h.Eq(outputTokenKey, lo.GetOrder(forwardOrderID).TokenOut())
	println("[INFO] factory-token forward order:", forwardOrderID, "input debit", inputBalanceBefore-inputToken.BalanceOf(aliceAddr), "input escrow", inputToken.BalanceOf(lo.Address())-inputEscrowBefore)

	aliceOutputBeforeFill := outputToken.BalanceOf(aliceAddr)
	devopsOutputBeforeFill := outputToken.BalanceOf(devopsAddr)
	keeperOutputBeforeFill := outputToken.BalanceOf(keeperAddr)
	protocolFeeOutputBeforeFill := outputToken.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingBeforeFill := feeAccruedByProtocolFee(outputTokenKey)
	forwardRouteArr := inputTokenKey + ":" + outputTokenKey + ":500"

	testing.SetRealm(keeperRealm)

	actualInput, routerOutput := lo.ExecuteOrder(cross(cur), forwardOrderID, 400, forwardRouteArr, "100")
	h.Eq(int64(400), actualInput)

	fee := h.FeeFor(routerOutput, lo.GetOrder(forwardOrderID).ExecutionFeeRate())
	h.Eq(aliceOutputBeforeFill+routerOutput-fee, outputToken.BalanceOf(aliceAddr))
	h.Eq(devopsOutputBeforeFill, outputToken.BalanceOf(devopsAddr))
	h.Eq(keeperOutputBeforeFill, outputToken.BalanceOf(keeperAddr))
	h.Ok(outputToken.BalanceOf(protocolFeeAddr)-protocolFeeOutputBeforeFill >= fee, "protocol_fee must receive the Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(outputTokenKey)-protocolFeeAccountingBeforeFill >= fee, "protocol_fee must account for the Limit execution fee")
	h.Eq(int64(0), outputToken.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(outputTokenKey))

	protocolFeeOutputAfterFill := outputToken.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingAfterFill := feeAccruedByProtocolFee(outputTokenKey)

	h.Eq(inputEscrowBefore+600, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputBalanceBefore-1000, inputToken.BalanceOf(aliceAddr))
	h.Eq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))

	order := lo.GetOrder(forwardOrderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
	h.Eq(int64(400), order.FilledInput())
	h.Eq(int64(600), order.RemainingInput())
	h.Eq(routerOutput, order.GrossOutput())
	h.Eq(fee, order.ExecutionFee())
	forwardSnapshot := *order
	println("[INFO] forward fill: input", actualInput, "gross output", routerOutput, "execution fee", fee, "owner net", outputToken.BalanceOf(aliceAddr)-aliceOutputBeforeFill, "remaining", order.RemainingInput())
	testing.SetRealm(aliceRealm)

	refundIn := lo.CancelOrder(cross(cur), forwardOrderID)
	h.Eq(int64(600), refundIn)
	h.Eq(inputBalanceBefore-400, inputToken.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	h.Eq(aliceOutputBeforeFill+routerOutput-fee, outputToken.BalanceOf(aliceAddr))
	h.Eq(devopsOutputBeforeFill, outputToken.BalanceOf(devopsAddr))
	h.Eq(protocolFeeOutputAfterFill, outputToken.BalanceOf(protocolFeeAddr))
	h.Eq(protocolFeeAccountingAfterFill, feeAccruedByProtocolFee(outputTokenKey))
	h.Eq(int64(400), forwardSnapshot.FilledInput())
	h.Eq(int64(0), forwardSnapshot.RefundedInput())
	h.Eq(int64(600), forwardSnapshot.RemainingInput())
	h.Eq(true, lo.GetOrder(forwardOrderID) == nil)
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(false, orders.Has(plimit.OrderKey(forwardOrderID)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, forwardOrderID)))
	println("[INFO] forward cancellation refund:", refundIn, "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow delta:", inputToken.BalanceOf(lo.Address())-inputEscrowBefore)
}

func mustMint(ledger *grc20.PrivateLedger, owner address, amount int64) {
	if err := ledger.Mint(owner, amount); err != nil {
		panic(err.Error())
	}
}

func approveFactoryToken(cur realm, ledger *grc20.PrivateLedger, spender address, amount int64) {
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err.Error())
	}
}

func feeAccruedByProtocolFee(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

// Output:
// [SCENARIO] Factory-token forward partial fill and cancellation refund
// [INFO] factory-token forward order: 1 input debit 1000 input escrow 1000
// [INFO] forward fill: input 400 gross output 398 execution fee 1 owner net 397 remaining 600
// [INFO] forward cancellation refund: 600 live indexes: 0 0 input escrow delta: 0
