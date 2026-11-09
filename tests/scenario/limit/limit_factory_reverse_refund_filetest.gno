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

var (
	adminAddr        = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm       = testing.NewUserRealm(adminAddr)
	ownerAddr        = testutils.TestAddress("factory-owner")
	ownerRealm       = testing.NewUserRealm(ownerAddr)
	keeperAddr       = testutils.TestAddress("factory-keeper")
	keeperRealm      = testing.NewUserRealm(keeperAddr)
	poolAddr         = access.MustGetAddress(prbac.ROLE_POOL.String())
	routerAddr       = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	devopsAddr       = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	protocolFeeAddr  = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	inputToken       *grc20.Token
	inputLedger      *grc20.PrivateLedger
	outputToken      *grc20.Token
	outputLedger     *grc20.PrivateLedger
	inputKey         string
	outputKey        string
	reverseOrderID   uint64
	inputBalance     int64
	outputBalance    int64
	inputEscrow      int64
	outputEscrow     int64
	ownerOutputFill  int64
	devopsOutputFill int64
	keeperOutputFill int64
	protocolAfter    int64
	accruedAfter     int64
	reverseGross     int64
	reverseFee       int64
	orderSnapshot    plimit.Order
)

func main(cur realm) {
	setupFactoryReverseTokens(cur)
	createFactoryReverseOrder(cur)
	fillFactoryReverseOrder(cur)
	cancelFactoryReverseOrder(cur)
	checkFactoryReverseCancellation()
	println("[SCENARIO] done")
}

func setupFactoryReverseTokens(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(ownerAddr, "owner")
	h.RegisterName(keeperAddr, "keeper")

	inputToken, inputLedger = grc20.NewToken("Limit Order Alpha", "LOALPHA", 6, 0, cur)
	inputKey = grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger = grc20.NewToken("Limit Order Beta", "LOBETA", 6, 1, cur)
	outputKey = grc20reg.Register(cross(cur), outputToken, "")

	h.Eq("gno.land/r/demo/main.LOALPHA", inputKey)
	h.Eq("gno.land/r/demo/main.LOBETA", outputKey)
	h.Eq(false, inputKey == outputKey)
	factoryReverseMustMint(inputLedger, ownerAddr, 30_000_000)
	factoryReverseMustMint(outputLedger, ownerAddr, 30_000_000)
}

func createFactoryReverseOrder(cur realm) {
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

	inputBalance = inputToken.BalanceOf(ownerAddr)
	outputBalance = outputToken.BalanceOf(ownerAddr)
	inputEscrow = inputToken.BalanceOf(lo.Address())
	outputEscrow = outputToken.BalanceOf(lo.Address())
	reverseOrderID = h.Create(
		0, cur, outputKey, inputKey,
		factoryReverseInput, 900, 0, time.Now().Unix()+86400,
	)
	h.Eq(uint64(1), reverseOrderID)
	h.Eq(outputBalance-factoryReverseInput, outputToken.BalanceOf(ownerAddr))
	h.Eq(inputBalance, inputToken.BalanceOf(ownerAddr))
	h.Eq(outputEscrow+factoryReverseInput, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	h.Eq(int64(0), outputToken.Allowance(ownerAddr, lo.Address()))
	h.Eq(factoryReverseInput, inputToken.Allowance(ownerAddr, lo.Address()))
	h.Eq(outputKey, lo.GetOrder(reverseOrderID).TokenIn())
	h.Eq(inputKey, lo.GetOrder(reverseOrderID).TokenOut())

	println()
}

func fillFactoryReverseOrder(cur realm) {
	ownerOutputFill = inputToken.BalanceOf(ownerAddr)
	devopsOutputFill = inputToken.BalanceOf(devopsAddr)
	keeperOutputFill = inputToken.BalanceOf(keeperAddr)
	protocolOutput := inputToken.BalanceOf(protocolFeeAddr)
	protocolAccrued := factoryReverseFeeAccrued(inputKey)
	reverseRoute := outputKey + ":" + inputKey + ":500"

	testing.SetRealm(keeperRealm)
	println("[SCENARIO] 2. Keeper fills part of the reverse order and sends the output-token fee")

	actualInput, routerOutput := h.Execute(0, cur, reverseOrderID, factoryReverseFill, reverseRoute, "0")
	h.Eq(factoryReverseFill, actualInput)

	fee := h.FeeFor(routerOutput, lo.GetOrder(reverseOrderID).ExecutionFeeRate())
	h.Eq(ownerOutputFill+routerOutput-fee, inputToken.BalanceOf(ownerAddr))
	h.Eq(devopsOutputFill, inputToken.BalanceOf(devopsAddr))
	h.Eq(keeperOutputFill, inputToken.BalanceOf(keeperAddr))
	h.Ok(inputToken.BalanceOf(protocolFeeAddr)-protocolOutput >= fee, "protocol_fee must receive the reverse Limit execution fee")
	h.Ok(factoryReverseFeeAccrued(inputKey)-protocolAccrued >= fee, "protocol_fee must account for the reverse Limit execution fee")
	h.Eq(int64(0), inputToken.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(inputKey))

	protocolAfter = inputToken.BalanceOf(protocolFeeAddr)
	accruedAfter = factoryReverseFeeAccrued(inputKey)

	h.Eq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	h.Eq(outputEscrow+factoryReverseInput-factoryReverseFill, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputBalance-factoryReverseInput, outputToken.BalanceOf(ownerAddr))

	order := lo.GetOrder(reverseOrderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, order.Status(time.Now().Unix()))
	h.Eq(factoryReverseFill, order.FilledInput())
	h.Eq(factoryReverseInput-factoryReverseFill, order.RemainingInput())
	h.Eq(routerOutput, order.GrossOutput())
	h.Eq(fee, order.ExecutionFee())

	reverseGross = routerOutput
	reverseFee = fee
	orderSnapshot = *order

	println()
}

func cancelFactoryReverseOrder(cur realm) {
	testing.SetRealm(ownerRealm)
	println("[SCENARIO] 3. Owner cancellation refunds only the unfilled reverse-order input")

	refundIn := h.Cancel(0, cur, reverseOrderID)
	h.Eq(factoryReverseInput-factoryReverseFill, refundIn)
	h.Eq(outputBalance-factoryReverseFill, outputToken.BalanceOf(ownerAddr))
	h.Eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	h.Eq(ownerOutputFill+reverseGross-reverseFee, inputToken.BalanceOf(ownerAddr))
	h.Eq(devopsOutputFill, inputToken.BalanceOf(devopsAddr))
	h.Eq(protocolAfter, inputToken.BalanceOf(protocolFeeAddr))
	h.Eq(accruedAfter, factoryReverseFeeAccrued(inputKey))

	println()
}

func checkFactoryReverseCancellation() {
	h.Eq(factoryReverseFill, orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(factoryReverseInput-factoryReverseFill, orderSnapshot.RemainingInput())
	h.Eq(reverseGross, orderSnapshot.GrossOutput())
	h.Eq(reverseFee, orderSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(reverseOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(reverseOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, reverseOrderID)))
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
// [INFO] CreateOrder by owner
//     input   : LOBETA -> LOALPHA, deposit 1000 LOBETA, minimum output 900 LOALPHA
//     debited : 1000 LOBETA from owner
//     order   : #1 by owner, LOBETA -> LOALPHA, OPEN
//     terms   : 1000 LOBETA for 900 LOALPHA, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 LOBETA, refunded 0 LOBETA, remaining 1000 LOBETA
//     output  : gross 0 LOALPHA, execution fee 0 LOALPHA, owner net 0 LOALPHA
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 LOBETA, 0 LOALPHA
//     pending : 0 LOBETA / 0 LOALPHA execution fees
//
// [SCENARIO] 2. Keeper fills part of the reverse order and sends the output-token fee
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 300 LOBETA, route gno.land/r/demo/main.LOBETA:gno.land/r/demo/main.LOALPHA:500, sqrt price limit 0
//     fill    : sold 300 LOBETA, pool output 298 LOALPHA, execution fee 1 LOALPHA
//     owner   : paid 297 LOALPHA to owner, input refund 0 LOBETA
//     total   : filled 300 LOBETA, pool output 298 LOALPHA, execution fee 1 LOALPHA, remaining 700 LOBETA
//     order   : #1 by owner, LOBETA -> LOALPHA, PARTIALLY_FILLED
//     terms   : 1000 LOBETA for 900 LOALPHA, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 300 LOBETA, refunded 0 LOBETA, remaining 700 LOBETA
//     output  : gross 298 LOALPHA, execution fee 1 LOALPHA, owner net 297 LOALPHA
//     indexes : 1 global, 1 owner entries
//     escrow  : 700 LOBETA, 0 LOALPHA
//     pending : 0 LOBETA / 0 LOALPHA execution fees
//
// [SCENARIO] 3. Owner cancellation refunds only the unfilled reverse-order input
// [INFO] CancelOrder #1 by owner
//     refund  : 700 LOBETA
//     settled : previously filled 300 LOBETA, gross 298 LOALPHA, execution fee 1 LOALPHA
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 LOBETA, 0 LOALPHA
//     pending : 0 LOBETA / 0 LOALPHA execution fees
//
// [SCENARIO] done
