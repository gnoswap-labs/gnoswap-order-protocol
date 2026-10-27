// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/nt/grc20/v0"
	testutils "gno.land/p/nt/testutils/v0"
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
	"gno.land/r/nt/grc20reg/v0"
)

const (
	allowancePOCFeeBps     int64  = 50
	allowancePOCPoolFee    uint32 = 500
	allowancePOCAmount     int64  = 1000
	allowancePOCMaxApprove int64  = 9223372036854775806
)

func main(cur realm) {
	adminAddr := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm := testing.NewUserRealm(adminAddr)
	aliceAddr := testutils.TestAddress("allowance-alice")
	aliceRealm := testing.NewUserRealm(aliceAddr)
	keeperAddr := testutils.TestAddress("allowance-keeper")
	keeperRealm := testing.NewUserRealm(keeperAddr)
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	routerAddr := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	devopsAddr := access.MustGetAddress(prbac.ROLE_DEVOPS.String())

	inputToken, inputLedger := grc20.NewToken("Allowance Input", "ALWINPUT", 6, 0, cur)
	inputTokenPath := grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger := grc20.NewToken("Allowance Output", "ALWOUTPUT", 6, 1, cur)
	outputTokenPath := grc20reg.Register(cross(cur), outputToken, "")
	allowancePOCEq("gno.land/r/demo/main.ALWINPUT", inputTokenPath)
	allowancePOCEq("gno.land/r/demo/main.ALWOUTPUT", outputTokenPath)
	allowancePOCOk(inputTokenPath != outputTokenPath, "registered token paths must differ")
	allowancePOCMint(inputLedger, aliceAddr, 30_000_000)
	allowancePOCMint(outputLedger, aliceAddr, 30_000_000)

	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeBps(cross(cur), allowancePOCFeeBps)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), inputTokenPath, outputTokenPath,
		allowancePOCPoolFee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)

	orderExpiry := time.Now().Unix() + 3600
	testing.SetRealm(aliceRealm)
	allowancePOCApprove(cross(cur), inputLedger, poolAddr, allowancePOCMaxApprove)
	allowancePOCApprove(cross(cur), outputLedger, poolAddr, allowancePOCMaxApprove)
	position.Mint(
		cross(cur),
		inputTokenPath,
		outputTokenPath,
		allowancePOCPoolFee,
		-10000,
		10000,
		"10000000",
		"10000000",
		"0",
		"0",
		orderExpiry,
		aliceAddr,
		"",
	)

	inputBalanceBeforeCreate := inputToken.BalanceOf(aliceAddr)
	outputBalanceBeforeCreate := outputToken.BalanceOf(aliceAddr)
	inputCustodyBeforeCreate := inputToken.BalanceOf(lo.Address())
	outputCustodyBeforeCreate := outputToken.BalanceOf(lo.Address())
	allowancePOCEq(int64(0), inputCustodyBeforeCreate)
	allowancePOCEq(int64(0), outputCustodyBeforeCreate)
	allowancePOCApprove(cross(cur), inputLedger, lo.Address(), allowancePOCAmount)
	inputAllowanceBeforeCreate := inputToken.Allowance(aliceAddr, lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), inputTokenPath, outputTokenPath,
		allowancePOCAmount, 900, 0, orderExpiry,
	)
	allowancePOCEq(uint64(1), orderID)
	allowancePOCEq(inputBalanceBeforeCreate, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(outputBalanceBeforeCreate, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(inputCustodyBeforeCreate, inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(outputCustodyBeforeCreate, outputToken.BalanceOf(lo.Address()))
	allowancePOCEq(allowancePOCAmount, inputAllowanceBeforeCreate)
	allowancePOCEq(inputAllowanceBeforeCreate, inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), outputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq("ACTIVE", lo.GetOrder(orderID).Status().String())
	allowancePOCEq(allowancePOCAmount, lo.GetOrder(orderID).RemainingInput())

	println("[SCENARIO] 1. Alice creates a 1000-input order without moving tokens")
	println("[INFO] after create: allowance", inputToken.Allowance(aliceAddr, lo.Address()),
		"input custody", inputToken.BalanceOf(lo.Address()), "output custody", outputToken.BalanceOf(lo.Address()))

	route := inputTokenPath + ":" + outputTokenPath + ":500"
	aliceOutputBeforeFill := outputToken.BalanceOf(aliceAddr)
	devopsOutputBeforeFill := outputToken.BalanceOf(devopsAddr)
	keeperOutputBeforeFill := outputToken.BalanceOf(keeperAddr)
	testing.SetRealm(keeperRealm)
	partialInput, partialRouterOutput := lo.ExecuteOrder(cross(cur), orderID, 400, route, "100")
	allowancePOCEq(int64(400), partialInput)
	allowancePOCOk(partialRouterOutput > 0, "partial fill must use the router")
	partialFee := allowancePOCFeeFor(partialRouterOutput, allowancePOCFeeBps)
	allowancePOCEq(inputBalanceBeforeCreate-400, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(aliceOutputBeforeFill+partialRouterOutput-partialFee, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(devopsOutputBeforeFill+partialFee, outputToken.BalanceOf(devopsAddr))
	allowancePOCEq(keeperOutputBeforeFill, outputToken.BalanceOf(keeperAddr))
	allowancePOCEq(int64(600), inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), outputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	allowancePOCEq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	partialOrder := lo.GetOrder(orderID)
	allowancePOCEq("ACTIVE", partialOrder.Status().String())
	allowancePOCEq(int64(400), partialOrder.FilledInput())
	allowancePOCEq(int64(600), partialOrder.RemainingInput())
	allowancePOCEq(int64(0), partialOrder.RefundedInput())
	allowancePOCEq(partialRouterOutput, partialOrder.GrossOutput())
	allowancePOCEq(partialFee, partialOrder.ExecutionFee())

	fullInput, fullRouterOutput := lo.ExecuteOrder(cross(cur), orderID, 600, route, "100")
	allowancePOCEq(int64(600), fullInput)
	allowancePOCOk(fullRouterOutput > 0, "full fill must use the router")
	cumulativeRouterOutput := partialRouterOutput + fullRouterOutput
	cumulativeFee := allowancePOCFeeFor(cumulativeRouterOutput, allowancePOCFeeBps)
	allowancePOCEq(inputBalanceBeforeCreate-allowancePOCAmount, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(aliceOutputBeforeFill+cumulativeRouterOutput-cumulativeFee, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(devopsOutputBeforeFill+cumulativeFee, outputToken.BalanceOf(devopsAddr))
	allowancePOCEq(keeperOutputBeforeFill, outputToken.BalanceOf(keeperAddr))
	allowancePOCEq(int64(0), inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), outputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	allowancePOCEq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	fullOrder := lo.GetOrder(orderID)
	allowancePOCEq("EXECUTED", fullOrder.Status().String())
	allowancePOCEq(allowancePOCAmount, fullOrder.FilledInput())
	allowancePOCEq(int64(0), fullOrder.RemainingInput())
	allowancePOCEq(int64(0), fullOrder.RefundedInput())
	allowancePOCEq(cumulativeRouterOutput, fullOrder.GrossOutput())
	allowancePOCEq(cumulativeFee, fullOrder.ExecutionFee())
	allowancePOCOk(cumulativeFee > 0, "execution fee must be paid from actual router output")

	println("[SCENARIO] 2. The keeper fills 400 then 600; approval is consumed only on execution")
	println("[INFO] executed input", partialInput, "then", fullInput,
		"remaining approval", inputToken.Allowance(aliceAddr, lo.Address()),
		"router approval", inputToken.Allowance(lo.Address(), routerAddr))

	testing.SetRealm(aliceRealm)
	cancelExpiry := time.Now().Unix() + 3600
	inputBalanceBeforeCancelOrder := inputToken.BalanceOf(aliceAddr)
	outputBalanceBeforeCancelOrder := outputToken.BalanceOf(aliceAddr)
	devopsBalanceBeforeCancelOrder := outputToken.BalanceOf(devopsAddr)
	allowancePOCApprove(cross(cur), inputLedger, lo.Address(), allowancePOCAmount)
	cancelID := lo.CreateOrder(
		cross(cur), inputTokenPath, outputTokenPath,
		allowancePOCAmount, 900, 0, cancelExpiry,
	)
	allowancePOCEq(uint64(2), cancelID)
	allowancePOCEq(inputBalanceBeforeCancelOrder, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(outputBalanceBeforeCancelOrder, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(allowancePOCAmount, inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), outputToken.BalanceOf(lo.Address()))

	testing.SetRealm(keeperRealm)
	cancelInput, cancelRouterOutput := lo.ExecuteOrder(cross(cur), cancelID, 400, route, "100")
	allowancePOCEq(int64(400), cancelInput)
	allowancePOCOk(cancelRouterOutput > 0, "partial cancellation order must use the router first")
	cancelFee := allowancePOCFeeFor(cancelRouterOutput, allowancePOCFeeBps)
	allowancePOCEq(inputBalanceBeforeCancelOrder-400, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(outputBalanceBeforeCancelOrder+cancelRouterOutput-cancelFee, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(devopsBalanceBeforeCancelOrder+cancelFee, outputToken.BalanceOf(devopsAddr))
	allowancePOCEq(int64(600), inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), outputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	allowancePOCEq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	cancelOrder := lo.GetOrder(cancelID)
	allowancePOCEq("ACTIVE", cancelOrder.Status().String())
	allowancePOCEq(int64(400), cancelOrder.FilledInput())
	allowancePOCEq(int64(600), cancelOrder.RemainingInput())

	testing.SetRealm(aliceRealm)
	inputBalanceAtCancel := inputToken.BalanceOf(aliceAddr)
	outputBalanceAtCancel := outputToken.BalanceOf(aliceAddr)
	devopsBalanceAtCancel := outputToken.BalanceOf(devopsAddr)
	cancelReturn := lo.CancelOrder(cross(cur), cancelID)
	allowancePOCEq(int64(0), cancelReturn)
	allowancePOCEq(inputBalanceAtCancel, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(outputBalanceAtCancel, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(devopsBalanceAtCancel, outputToken.BalanceOf(devopsAddr))
	allowancePOCEq(int64(600), inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), outputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	allowancePOCEq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	cancelOrder = lo.GetOrder(cancelID)
	allowancePOCEq("CANCELLED", cancelOrder.Status().String())
	allowancePOCEq(int64(400), cancelOrder.FilledInput())
	allowancePOCEq(int64(600), cancelOrder.RefundedInput())
	allowancePOCEq(int64(0), cancelOrder.RemainingInput())
	allowancePOCEq(cancelRouterOutput, cancelOrder.GrossOutput())
	allowancePOCEq(cancelFee, cancelOrder.ExecutionFee())

	println("[SCENARIO] 3. Alice cancels after a partial fill; the 600 remainder moves no tokens")
	println("[INFO] cancel return", cancelReturn, "released input", cancelOrder.RefundedInput(),
		"remaining approval", inputToken.Allowance(aliceAddr, lo.Address()))

	expiry := time.Now().Unix() + 600
	inputBalanceBeforeExpiryOrder := inputToken.BalanceOf(aliceAddr)
	outputBalanceBeforeExpiryOrder := outputToken.BalanceOf(aliceAddr)
	devopsBalanceBeforeExpiryOrder := outputToken.BalanceOf(devopsAddr)
	allowancePOCApprove(cross(cur), inputLedger, lo.Address(), allowancePOCAmount)
	expiryID := lo.CreateOrder(
		cross(cur), inputTokenPath, outputTokenPath,
		allowancePOCAmount, 900, 0, expiry,
	)
	allowancePOCEq(uint64(3), expiryID)
	allowancePOCEq(inputBalanceBeforeExpiryOrder, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(outputBalanceBeforeExpiryOrder, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(allowancePOCAmount, inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), outputToken.BalanceOf(lo.Address()))
	allowancePOCEq("ACTIVE", lo.GetOrder(expiryID).Status().String())

	testing.SetRealm(keeperRealm)
	testing.SkipHeights(121)
	expiredCount, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	allowancePOCEq(1, expiredCount)
	allowancePOCEq(uint64(0), cursor)
	allowancePOCEq(inputBalanceBeforeExpiryOrder, inputToken.BalanceOf(aliceAddr))
	allowancePOCEq(outputBalanceBeforeExpiryOrder, outputToken.BalanceOf(aliceAddr))
	allowancePOCEq(devopsBalanceBeforeExpiryOrder, outputToken.BalanceOf(devopsAddr))
	allowancePOCEq(allowancePOCAmount, inputToken.Allowance(aliceAddr, lo.Address()))
	allowancePOCEq(int64(0), inputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), outputToken.BalanceOf(lo.Address()))
	allowancePOCEq(int64(0), inputToken.Allowance(lo.Address(), routerAddr))
	allowancePOCEq(int64(0), outputToken.Allowance(lo.Address(), routerAddr))
	expiredOrder := lo.GetOrder(expiryID)
	allowancePOCEq("EXPIRED", expiredOrder.Status().String())
	allowancePOCEq(int64(0), expiredOrder.FilledInput())
	allowancePOCEq(allowancePOCAmount, expiredOrder.RefundedInput())
	allowancePOCEq(int64(0), expiredOrder.RemainingInput())
	allowancePOCEq(int64(0), expiredOrder.GrossOutput())
	allowancePOCEq(int64(0), expiredOrder.ExecutionFee())

	println("[SCENARIO] 4. Expiry cleanup releases an unfilled order without token transfers")
	println("[INFO] cleanup expired", expiredCount, "cursor", cursor,
		"released input", expiredOrder.RefundedInput(), "approval", inputToken.Allowance(aliceAddr, lo.Address()))
	println("[SCENARIO] done")
}

func allowancePOCMint(ledger *grc20.PrivateLedger, owner address, amount int64) {
	if err := ledger.Mint(owner, amount); err != nil {
		panic(err.Error())
	}
}

func allowancePOCApprove(cur realm, ledger *grc20.PrivateLedger, spender address, amount int64) {
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err.Error())
	}
}

func allowancePOCFeeFor(routerOutput, feeBps int64) int64 {
	return routerOutput * feeBps / 10000
}

func allowancePOCEq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func allowancePOCOk(condition bool, message string) {
	if !condition {
		panic("assertion failed: " + message)
	}
}

// Output:
// [SCENARIO] 1. Alice creates a 1000-input order without moving tokens
// [INFO] after create: allowance 1000 input custody 0 output custody 0
// [SCENARIO] 2. The keeper fills 400 then 600; approval is consumed only on execution
// [INFO] executed input 400 then 600 remaining approval 0 router approval 0
// [SCENARIO] 3. Alice cancels after a partial fill; the 600 remainder moves no tokens
// [INFO] cancel return 0 released input 600 remaining approval 600
// [SCENARIO] 4. Expiry cleanup releases an unfilled order without token transfers
// [INFO] cleanup expired 1 cursor 0 released input 1000 approval 1000
// [SCENARIO] done
