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
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr        = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm       = testing.NewUserRealm(adminAddr)
	aliceAddr        = testutils.TestAddress("factory-owner")
	aliceRealm       = testing.NewUserRealm(aliceAddr)
	keeperAddr       = testutils.TestAddress("factory-keeper")
	keeperRealm      = testing.NewUserRealm(keeperAddr)
	poolAddr         = access.MustGetAddress(prbac.ROLE_POOL.String())
	routerAddr       = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	devopsAddr       = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr  = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	inputToken       *grc20.Token
	outputToken      *grc20.Token
	inputTokenKey    string
	outputTokenKey   string
	orderExpiry      int64
	forwardOrderID   uint64
	inputBalance     int64
	outputBalance    int64
	inputEscrow      int64
	outputEscrow     int64
	aliceOutputFill  int64
	devopsOutputFill int64
	keeperOutputFill int64
	protocolAfter    int64
	accruedAfter     int64
	forwardGross     int64
	forwardFee       int64
	forwardSnapshot  plimit.Order
)

func main(cur realm) {
	setupFactoryForward(cur)
	createFactoryForwardOrder(cur)
	fillFactoryForwardOrder(cur)
	cancelFactoryForwardOrder(cur)
	checkFactoryForwardCancellation()
	println("[SCENARIO] done")
}

func setupFactoryForward(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "owner")
	h.RegisterName(keeperAddr, "keeper")

	var (
		inputLedger  *grc20.PrivateLedger
		outputLedger *grc20.PrivateLedger
	)

	inputToken, inputLedger = grc20.NewToken("Limit Order Alpha", "LOALPHA", 6, 0, cur)
	inputTokenKey = grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger = grc20.NewToken("Limit Order Beta", "LOBETA", 6, 1, cur)
	outputTokenKey = grc20reg.Register(cross(cur), outputToken, "")

	h.Eq("gno.land/r/demo/main.LOALPHA", inputTokenKey)
	h.Eq("gno.land/r/demo/main.LOBETA", outputTokenKey)
	h.Ok(inputTokenKey != outputTokenKey, "factory tokens must have distinct registered paths")
	mustMint(inputLedger, aliceAddr, 30_000_000)
	mustMint(outputLedger, aliceAddr, 30_000_000)

	timeout := time.Now().Unix() + 3600
	orderExpiry = time.Now().Unix() + 86400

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
}

func createFactoryForwardOrder(cur realm) {
	println("[SCENARIO] 1. Create a factory-token forward order with dedicated input escrow")

	inputBalance = inputToken.BalanceOf(aliceAddr)
	outputBalance = outputToken.BalanceOf(aliceAddr)
	inputEscrow = inputToken.BalanceOf(lo.Address())
	outputEscrow = outputToken.BalanceOf(lo.Address())

	forwardOrderID = h.Create(0, cur, inputTokenKey, outputTokenKey, 1000, 900, 0, orderExpiry)
	h.Eq(uint64(1), forwardOrderID)
	h.Eq(inputBalance-1000, inputToken.BalanceOf(aliceAddr))
	h.Eq(outputBalance, outputToken.BalanceOf(aliceAddr))
	h.Eq(inputEscrow+1000, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	h.Eq(int64(0), inputToken.Allowance(aliceAddr, lo.Address()))
	h.Eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))
	h.Eq(inputTokenKey, lo.GetOrder(forwardOrderID).TokenIn())
	h.Eq(outputTokenKey, lo.GetOrder(forwardOrderID).TokenOut())

	println()
}

func fillFactoryForwardOrder(cur realm) {
	aliceOutputFill = outputToken.BalanceOf(aliceAddr)
	devopsOutputFill = outputToken.BalanceOf(devopsAddr)
	keeperOutputFill = outputToken.BalanceOf(keeperAddr)
	protocolOutput := outputToken.BalanceOf(protocolFeeAddr)
	protocolAccrued := feeAccruedByProtocolFee(outputTokenKey)
	forwardRoute := inputTokenKey + ":" + outputTokenKey + ":500"

	testing.SetRealm(keeperRealm)
	println("[SCENARIO] 2. Keeper partially fills the order and forwards the execution fee")

	actualInput, routerOutput := h.Execute(0, cur, forwardOrderID, 400, forwardRoute, "0")
	h.Eq(int64(400), actualInput)

	fee := h.FeeFor(routerOutput, lo.GetOrder(forwardOrderID).ExecutionFeeRate())
	h.Eq(aliceOutputFill+routerOutput-fee, outputToken.BalanceOf(aliceAddr))
	h.Eq(devopsOutputFill, outputToken.BalanceOf(devopsAddr))
	h.Eq(keeperOutputFill, outputToken.BalanceOf(keeperAddr))
	h.Ok(outputToken.BalanceOf(protocolFeeAddr)-protocolOutput >= fee, "protocol_fee must receive the Limit execution fee")
	h.Ok(feeAccruedByProtocolFee(outputTokenKey)-protocolAccrued >= fee, "protocol_fee must account for the Limit execution fee")
	h.Eq(int64(0), outputToken.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(outputTokenKey))

	protocolAfter = outputToken.BalanceOf(protocolFeeAddr)
	accruedAfter = feeAccruedByProtocolFee(outputTokenKey)

	h.Eq(inputEscrow+600, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputBalance-1000, inputToken.BalanceOf(aliceAddr))
	h.Eq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))

	order := lo.GetOrder(forwardOrderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
	h.Eq(int64(400), order.FilledInput())
	h.Eq(int64(600), order.RemainingInput())
	h.Eq(routerOutput, order.GrossOutput())
	h.Eq(fee, order.ExecutionFee())

	forwardGross = routerOutput
	forwardFee = fee
	forwardSnapshot = *order

	println()
}

func cancelFactoryForwardOrder(cur realm) {
	testing.SetRealm(aliceRealm)
	println("[SCENARIO] 3. Owner cancels the partial order and receives only its remaining input")

	refundIn := h.Cancel(0, cur, forwardOrderID)
	h.Eq(int64(600), refundIn)
	h.Eq(inputBalance-400, inputToken.BalanceOf(aliceAddr))
	h.Eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	h.Eq(aliceOutputFill+forwardGross-forwardFee, outputToken.BalanceOf(aliceAddr))
	h.Eq(devopsOutputFill, outputToken.BalanceOf(devopsAddr))
	h.Eq(protocolAfter, outputToken.BalanceOf(protocolFeeAddr))
	h.Eq(accruedAfter, feeAccruedByProtocolFee(outputTokenKey))

	println()
}

func checkFactoryForwardCancellation() {
	h.Eq(int64(400), forwardSnapshot.FilledInput())
	h.Eq(int64(0), forwardSnapshot.RefundedInput())
	h.Eq(int64(600), forwardSnapshot.RemainingInput())
	h.Eq(true, lo.GetOrder(forwardOrderID) == nil)
	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(false, orders.Has(plimit.OrderKey(forwardOrderID)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, forwardOrderID)))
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
// [SCENARIO] 1. Create a factory-token forward order with dedicated input escrow
// [INFO] CreateOrder by owner
//     input   : LOALPHA -> LOBETA, deposit 1000 LOALPHA, minimum output 900 LOBETA
//     debited : 1000 LOALPHA from owner
//     order   : #1 by owner, LOALPHA -> LOBETA, OPEN
//     terms   : 1000 LOALPHA for 900 LOBETA, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 LOALPHA, refunded 0 LOALPHA, remaining 1000 LOALPHA
//     output  : gross 0 LOBETA, execution fee 0 LOBETA, owner net 0 LOBETA
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 LOALPHA, 0 LOBETA
//     pending : 0 LOALPHA / 0 LOBETA execution fees
//
// [SCENARIO] 2. Keeper partially fills the order and forwards the execution fee
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 400 LOALPHA, route gno.land/r/demo/main.LOALPHA:gno.land/r/demo/main.LOBETA:500, sqrt price limit 0
//     fill    : sold 400 LOALPHA, pool output 398 LOBETA, execution fee 1 LOBETA
//     owner   : paid 397 LOBETA to owner, input refund 0 LOALPHA
//     total   : filled 400 LOALPHA, pool output 398 LOBETA, execution fee 1 LOBETA, remaining 600 LOALPHA
//     order   : #1 by owner, LOALPHA -> LOBETA, PARTIALLY_FILLED
//     terms   : 1000 LOALPHA for 900 LOBETA, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 400 LOALPHA, refunded 0 LOALPHA, remaining 600 LOALPHA
//     output  : gross 398 LOBETA, execution fee 1 LOBETA, owner net 397 LOBETA
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 LOALPHA, 0 LOBETA
//     pending : 0 LOALPHA / 0 LOBETA execution fees
//
// [SCENARIO] 3. Owner cancels the partial order and receives only its remaining input
// [INFO] CancelOrder #1 by owner
//     refund  : 600 LOALPHA
//     settled : previously filled 400 LOALPHA, gross 398 LOBETA, execution fee 1 LOBETA
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 LOALPHA, 0 LOBETA
//     pending : 0 LOALPHA / 0 LOBETA execution fees
//
// [SCENARIO] done
