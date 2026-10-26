// PKGPATH: gno.land/r/demo/main

package main

import (
	"strings"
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
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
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

	inputToken, inputLedger := grc20.NewToken("Limit Order Alpha", "LOALPHA", 6, 0, cur)
	inputTokenKey := grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger := grc20.NewToken("Limit Order Beta", "LOBETA", 6, 1, cur)
	outputTokenKey := grc20reg.Register(cross(cur), outputToken, "")
	eq("gno.land/r/demo/main.LOALPHA", inputTokenKey)
	eq("gno.land/r/demo/main.LOBETA", outputTokenKey)
	ok(inputTokenKey != outputTokenKey, "factory tokens must have distinct registered paths")
	mustMint(inputLedger, aliceAddr, 30_000_000)
	mustMint(outputLedger, aliceAddr, 30_000_000)

	poolPath := pool.GetPoolPath(inputTokenKey, outputTokenKey, fee500)
	timeout := time.Now().Unix() + 3600
	orderExpiry := time.Now().Unix() + 86400

	testing.SetRealm(adminRealm)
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
		0, cur, poolPath, "gno.land/r/demo/main", outputTokenKey,
		"[GNOSWAP-ORDER-LIMIT-002]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)
	assertInvalidRegistryOrderNoEffects(
		0, cur, poolPath, inputTokenKey, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5",
		"[GNOSWAP-ORDER-LIMIT-003]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)
	assertInvalidRegistryOrderNoEffects(
		0, cur, poolPath, "gno.land/r/demo/main.UNREGISTERED", outputTokenKey,
		"[GNOSWAP-ORDER-LIMIT-002]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)
	assertInvalidRegistryOrderNoEffects(
		0, cur, poolPath, inputTokenKey, "gno.land/r/demo/main.UNREGISTERED",
		"[GNOSWAP-ORDER-LIMIT-003]", inputToken, outputToken, aliceAddr,
		inputBalanceBefore, outputBalanceBefore, inputEscrowBefore, outputEscrowBefore,
		inputAllowanceBefore, outputAllowanceBefore, orderExpiry,
	)

	forwardOrderID := lo.CreateOrder(
		cross(cur), poolPath, inputTokenKey, outputTokenKey,
		1000, 900, 0, orderExpiry,
	)
	eq(uint64(1), forwardOrderID)
	eq(inputBalanceBefore-1000, inputToken.BalanceOf(aliceAddr))
	eq(outputBalanceBefore, outputToken.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	eq(int64(0), inputToken.Allowance(aliceAddr, lo.Address()))
	eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))
	eq(inputTokenKey, field(lo.GetOrderJSON(forwardOrderID), "tokenIn"))
	eq(outputTokenKey, field(lo.GetOrderJSON(forwardOrderID), "tokenOut"))
	eq(poolPath, field(lo.GetOrderJSON(forwardOrderID), "poolPath"))
	eq("1", lo.GetOrderIDs(0, 10))

	aliceOutputBeforeFill := outputToken.BalanceOf(aliceAddr)
	devopsOutputBeforeFill := outputToken.BalanceOf(devopsAddr)
	keeperOutputBeforeFill := outputToken.BalanceOf(keeperAddr)
	testing.SetRealm(keeperRealm)
	actualInput, routerOutput := lo.ExecuteOrder(cross(cur), forwardOrderID, 400)
	eq(int64(400), actualInput)
	fee := feeFor(routerOutput, 50)
	eq(aliceOutputBeforeFill+routerOutput-fee, outputToken.BalanceOf(aliceAddr))
	eq(devopsOutputBeforeFill+fee, outputToken.BalanceOf(devopsAddr))
	eq(keeperOutputBeforeFill, outputToken.BalanceOf(keeperAddr))
	eq(inputEscrowBefore+600, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	eq(inputBalanceBefore-1000, inputToken.BalanceOf(aliceAddr))
	eq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	eq(int64(1000), outputToken.Allowance(aliceAddr, lo.Address()))

	orderJSON := lo.GetOrderJSON(forwardOrderID)
	eq("ACTIVE", field(orderJSON, "status"))
	eq("400", field(orderJSON, "filledInput"))
	eq("600", field(orderJSON, "remainingInput"))
	eq(intToString(routerOutput), field(orderJSON, "grossOutput"))
	eq(intToString(fee), field(orderJSON, "executionFee"))

	testing.SetRealm(aliceRealm)
	refundIn := lo.CancelOrder(cross(cur), forwardOrderID)
	eq(int64(600), refundIn)
	eq(inputBalanceBefore-400, inputToken.BalanceOf(aliceAddr))
	eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	eq(aliceOutputBeforeFill+routerOutput-fee, outputToken.BalanceOf(aliceAddr))
	eq(devopsOutputBeforeFill+fee, outputToken.BalanceOf(devopsAddr))
	orderJSON = lo.GetOrderJSON(forwardOrderID)
	eq("CANCELLED", field(orderJSON, "status"))
	eq("400", field(orderJSON, "filledInput"))
	eq("600", field(orderJSON, "refundedInput"))
	eq("0", field(orderJSON, "remainingInput"))

	inputBalanceBefore = inputToken.BalanceOf(aliceAddr)
	outputBalanceBefore = outputToken.BalanceOf(aliceAddr)
	inputEscrowBefore = inputToken.BalanceOf(lo.Address())
	outputEscrowBefore = outputToken.BalanceOf(lo.Address())
	reverseOrderID := lo.CreateOrder(
		cross(cur), poolPath, outputTokenKey, inputTokenKey,
		1000, 900, 0, orderExpiry,
	)
	eq(uint64(2), reverseOrderID)
	eq(outputBalanceBefore-1000, outputToken.BalanceOf(aliceAddr))
	eq(inputBalanceBefore, inputToken.BalanceOf(aliceAddr))
	eq(outputEscrowBefore+1000, outputToken.BalanceOf(lo.Address()))
	eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	eq(int64(0), outputToken.Allowance(aliceAddr, lo.Address()))
	eq(int64(0), inputToken.Allowance(aliceAddr, lo.Address()))
	eq(outputTokenKey, field(lo.GetOrderJSON(reverseOrderID), "tokenIn"))
	eq(inputTokenKey, field(lo.GetOrderJSON(reverseOrderID), "tokenOut"))
	eq(poolPath, field(lo.GetOrderJSON(reverseOrderID), "poolPath"))
	eq("1,2", lo.GetOrderIDs(0, 10))

	aliceInputBeforeReverseFill := inputToken.BalanceOf(aliceAddr)
	devopsInputBeforeReverseFill := inputToken.BalanceOf(devopsAddr)
	keeperInputBeforeReverseFill := inputToken.BalanceOf(keeperAddr)
	testing.SetRealm(keeperRealm)
	reverseActualInput, reverseRouterOutput := lo.ExecuteOrder(cross(cur), reverseOrderID, 300)
	eq(int64(300), reverseActualInput)
	reverseFee := feeFor(reverseRouterOutput, 50)
	eq(aliceInputBeforeReverseFill+reverseRouterOutput-reverseFee, inputToken.BalanceOf(aliceAddr))
	eq(devopsInputBeforeReverseFill+reverseFee, inputToken.BalanceOf(devopsAddr))
	eq(keeperInputBeforeReverseFill, inputToken.BalanceOf(keeperAddr))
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
	eq(devopsInputBeforeReverseFill+reverseFee, inputToken.BalanceOf(devopsAddr))
	orderJSON = lo.GetOrderJSON(reverseOrderID)
	eq("CANCELLED", field(orderJSON, "status"))
	eq("300", field(orderJSON, "filledInput"))
	eq("700", field(orderJSON, "refundedInput"))
	eq("0", field(orderJSON, "remainingInput"))
	eq(intToString(reverseRouterOutput), field(orderJSON, "grossOutput"))
	eq(intToString(reverseFee), field(orderJSON, "executionFee"))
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
	poolPath string,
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
		lo.CreateOrder(cross(rlm), poolPath, inputTokenKey, outputTokenKey, 1000, 900, 0, expiredAt)
	})
	eq(inputBalance, inputToken.BalanceOf(owner))
	eq(outputBalance, outputToken.BalanceOf(owner))
	eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	eq(inputAllowance, inputToken.Allowance(owner, lo.Address()))
	eq(outputAllowance, outputToken.Allowance(owner, lo.Address()))
	eq("", lo.GetOrderIDs(0, 100))
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
}

func field(jsonText string, key string) string {
	marker := `"` + key + `":"`
	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}
	start += len(marker)
	end := strings.Index(jsonText[start:], `"`)
	if end < 0 {
		panic("unterminated field " + key + " in " + jsonText)
	}
	return jsonText[start : start+end]
}

func intToString(value int64) string {
	return ufmt.Sprintf("%d", value)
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
