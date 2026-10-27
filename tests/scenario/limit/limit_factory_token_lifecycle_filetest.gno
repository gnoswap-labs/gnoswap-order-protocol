// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/nt/grc20/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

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

var t = &testing.T{}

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

	inputToken, inputLedger := grc20.NewToken("Limit Order Alpha", "LOALPHA", 6, 0, cur)
	inputTokenKey := grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger := grc20.NewToken("Limit Order Beta", "LOBETA", 6, 1, cur)
	outputTokenKey := grc20reg.Register(cross(cur), outputToken, "")
	eq("gno.land/r/demo/main.LOALPHA", inputTokenKey)
	eq("gno.land/r/demo/main.LOBETA", outputTokenKey)
	ok(inputTokenKey != outputTokenKey, "factory tokens must have distinct registered paths")
	mustMint(inputLedger, aliceAddr, 30_000_000)
	mustMint(outputLedger, aliceAddr, 30_000_000)

	timeout := time.Now().Unix() + 3600
	orderExpiry := time.Now().Unix() + 86400

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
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
	inputAllowanceBefore := inputToken.Allowance(aliceAddr, lo.Address())
	outputAllowanceBefore := outputToken.Allowance(aliceAddr, lo.Address())

	assertInvalidRegistryOrderNoEffects(
		0, cur, "gno.land/r/demo/main", outputTokenKey,
		"[GNOSWAP-ORDER-LIMIT-001]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)
	assertInvalidRegistryOrderNoEffects(
		0, cur, inputTokenKey, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5",
		"[GNOSWAP-ORDER-LIMIT-002]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)
	assertInvalidRegistryOrderNoEffects(
		0, cur, "gno.land/r/demo/main.UNREGISTERED", outputTokenKey,
		"[GNOSWAP-ORDER-LIMIT-001]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)
	assertInvalidRegistryOrderNoEffects(
		0, cur, inputTokenKey, "gno.land/r/demo/main.UNREGISTERED",
		"[GNOSWAP-ORDER-LIMIT-002]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)

	forwardOrderID := lo.CreateOrder(
		cross(cur), inputTokenKey, outputTokenKey,
		1000, 900, 0, orderExpiry,
	)
	eq(uint64(1), forwardOrderID)
	eq(inputBalanceBefore-1000, inputToken.BalanceOf(aliceAddr))
	eq(outputBalanceBefore, outputToken.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	eq(int64(0), inputToken.Allowance(aliceAddr, lo.Address()))
	eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))
	eq(inputTokenKey, lo.GetOrder(forwardOrderID).TokenIn())
	eq(outputTokenKey, lo.GetOrder(forwardOrderID).TokenOut())

	aliceOutputBeforeFill := outputToken.BalanceOf(aliceAddr)
	devopsOutputBeforeFill := outputToken.BalanceOf(devopsAddr)
	keeperOutputBeforeFill := outputToken.BalanceOf(keeperAddr)
	protocolFeeOutputBeforeFill := outputToken.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingBeforeFill := feeAccruedByProtocolFee(outputTokenKey)
	forwardRouteArr := inputTokenKey + ":" + outputTokenKey + ":500"
	testing.SetRealm(keeperRealm)
	actualInput, routerOutput := lo.ExecuteOrder(cross(cur), forwardOrderID, 400, forwardRouteArr, "100")
	eq(int64(400), actualInput)
	fee := feeFor(routerOutput, 50)
	eq(aliceOutputBeforeFill+routerOutput-fee, outputToken.BalanceOf(aliceAddr))
	eq(devopsOutputBeforeFill, outputToken.BalanceOf(devopsAddr))
	eq(keeperOutputBeforeFill, outputToken.BalanceOf(keeperAddr))
	ok(outputToken.BalanceOf(protocolFeeAddr)-protocolFeeOutputBeforeFill >= fee,
		"protocol_fee must receive the Limit execution fee")
	ok(feeAccruedByProtocolFee(outputTokenKey)-protocolFeeAccountingBeforeFill >= fee,
		"protocol_fee must account for the Limit execution fee")
	eq(int64(0), outputToken.Allowance(lo.Address(), protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(outputTokenKey))
	protocolFeeOutputAfterFill := outputToken.BalanceOf(protocolFeeAddr)
	protocolFeeAccountingAfterFill := feeAccruedByProtocolFee(outputTokenKey)
	eq(inputEscrowBefore+600, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	eq(inputBalanceBefore-1000, inputToken.BalanceOf(aliceAddr))
	eq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))

	order := lo.GetOrder(forwardOrderID)
	eq("ACTIVE", order.Status().String())
	eq(int64(400), order.FilledInput())
	eq(int64(600), order.RemainingInput())
	eq(routerOutput, order.GrossOutput())
	eq(fee, order.ExecutionFee())
	testing.SetRealm(aliceRealm)
	refundIn := lo.CancelOrder(cross(cur), forwardOrderID)
	eq(int64(600), refundIn)
	eq(inputBalanceBefore-400, inputToken.BalanceOf(aliceAddr))
	eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	eq(aliceOutputBeforeFill+routerOutput-fee, outputToken.BalanceOf(aliceAddr))
	eq(devopsOutputBeforeFill, outputToken.BalanceOf(devopsAddr))
	eq(protocolFeeOutputAfterFill, outputToken.BalanceOf(protocolFeeAddr))
	eq(protocolFeeAccountingAfterFill, feeAccruedByProtocolFee(outputTokenKey))
	order = lo.GetOrder(forwardOrderID)
	eq("CANCELLED", order.Status().String())
	eq(int64(400), order.FilledInput())
	eq(int64(600), order.RefundedInput())
	eq(int64(0), order.RemainingInput())
	inputBalanceBefore = inputToken.BalanceOf(aliceAddr)
	outputBalanceBefore = outputToken.BalanceOf(aliceAddr)
	inputEscrowBefore = inputToken.BalanceOf(lo.Address())
	outputEscrowBefore = outputToken.BalanceOf(lo.Address())
	reverseOrderID := lo.CreateOrder(
		cross(cur), outputTokenKey, inputTokenKey,
		1000, 900, 0, orderExpiry,
	)
	eq(uint64(2), reverseOrderID)
	eq(outputBalanceBefore-1000, outputToken.BalanceOf(aliceAddr))
	eq(inputBalanceBefore, inputToken.BalanceOf(aliceAddr))
	eq(outputEscrowBefore+1000, outputToken.BalanceOf(lo.Address()))
	eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	eq(int64(0), outputToken.Allowance(aliceAddr, lo.Address()))
	eq(int64(0), inputToken.Allowance(aliceAddr, lo.Address()))
	eq(outputTokenKey, lo.GetOrder(reverseOrderID).TokenIn())
	eq(inputTokenKey, lo.GetOrder(reverseOrderID).TokenOut())

	aliceInputBeforeReverseFill := inputToken.BalanceOf(aliceAddr)
	devopsInputBeforeReverseFill := inputToken.BalanceOf(devopsAddr)
	keeperInputBeforeReverseFill := inputToken.BalanceOf(keeperAddr)
	reverseProtocolFeeBeforeFill := inputToken.BalanceOf(protocolFeeAddr)
	reverseProtocolFeeAccountingBeforeFill := feeAccruedByProtocolFee(inputTokenKey)
	reverseRouteArr := outputTokenKey + ":" + inputTokenKey + ":500"
	testing.SetRealm(keeperRealm)
	reverseActualInput, reverseRouterOutput := lo.ExecuteOrder(cross(cur), reverseOrderID, 300, reverseRouteArr, "100")
	eq(int64(300), reverseActualInput)
	reverseFee := feeFor(reverseRouterOutput, 50)
	eq(aliceInputBeforeReverseFill+reverseRouterOutput-reverseFee, inputToken.BalanceOf(aliceAddr))
	eq(devopsInputBeforeReverseFill, inputToken.BalanceOf(devopsAddr))
	eq(keeperInputBeforeReverseFill, inputToken.BalanceOf(keeperAddr))
	ok(inputToken.BalanceOf(protocolFeeAddr)-reverseProtocolFeeBeforeFill >= reverseFee,
		"protocol_fee must receive the reverse Limit execution fee")
	ok(feeAccruedByProtocolFee(inputTokenKey)-reverseProtocolFeeAccountingBeforeFill >= reverseFee,
		"protocol_fee must account for the reverse Limit execution fee")
	eq(int64(0), inputToken.Allowance(lo.Address(), protocolFeeAddr))
	eq(int64(0), lo.GetPendingProtocolFeeAmount(inputTokenKey))
	reverseProtocolFeeAfterFill := inputToken.BalanceOf(protocolFeeAddr)
	reverseProtocolFeeAccountingAfterFill := feeAccruedByProtocolFee(inputTokenKey)
	eq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	eq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	eq(outputEscrowBefore+700, outputToken.BalanceOf(lo.Address()))
	eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	eq(outputBalanceBefore-1000, outputToken.BalanceOf(aliceAddr))

	testing.SetRealm(aliceRealm)
	eq(int64(700), lo.CancelOrder(cross(cur), reverseOrderID))
	eq(outputBalanceBefore-300, outputToken.BalanceOf(aliceAddr))
	eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	eq(aliceInputBeforeReverseFill+reverseRouterOutput-reverseFee, inputToken.BalanceOf(aliceAddr))
	eq(devopsInputBeforeReverseFill, inputToken.BalanceOf(devopsAddr))
	eq(reverseProtocolFeeAfterFill, inputToken.BalanceOf(protocolFeeAddr))
	eq(reverseProtocolFeeAccountingAfterFill, feeAccruedByProtocolFee(inputTokenKey))
	order = lo.GetOrder(reverseOrderID)
	eq("CANCELLED", order.Status().String())
	eq(int64(300), order.FilledInput())
	eq(int64(700), order.RefundedInput())
	eq(int64(0), order.RemainingInput())
	eq(reverseRouterOutput, order.GrossOutput())
	eq(reverseFee, order.ExecutionFee())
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

func assertInvalidRegistryOrderNoEffects(
	_ int,
	rlm realm,
	inputTokenKey string,
	outputTokenKey string,
	code string,
	inputToken *grc20.Token,
	outputToken *grc20.Token,
	owner address,
	inputBalance int64,
	outputBalance int64,
	inputEscrow int64,
	outputEscrow int64,
	inputAllowance int64,
	outputAllowance int64,
	expiredAt int64,
) {
	aborts(0, rlm, code, func() {
		lo.CreateOrder(cross(rlm), inputTokenKey, outputTokenKey, 1000, 900, 0, expiredAt)
	})
	eq(inputBalance, inputToken.BalanceOf(owner))
	eq(outputBalance, outputToken.BalanceOf(owner))
	eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	eq(inputAllowance, inputToken.Allowance(owner, lo.Address()))
	eq(outputAllowance, outputToken.Allowance(owner, lo.Address()))
	eq(true, lo.GetOrder(1) == nil)
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}
func feeAccruedByProtocolFee(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func ok(condition bool, message string) {
	if !condition {
		panic("assertion failed: " + message)
	}
}

func aborts(_ int, rlm realm, code string, fn func()) {
	if !uassert.AbortsContains(t, rlm, code, fn) {
		panic("expected abort " + code)
	}
}
