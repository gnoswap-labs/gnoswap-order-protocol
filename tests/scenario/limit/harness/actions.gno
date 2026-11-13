package harness

import (
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/common"
	lo "gno.land/r/gnoswap/order/limit"
)

// Create preserves the caller's funding and approval policy; it only creates the order.
func Create(_ int, rlm realm, tokenIn, tokenOut string, making, taking, slippageBps, expiresAt int64) uint64 {
	owner := rlm.Address()
	ownerBefore := common.BalanceOf(tokenIn, owner)
	escrowBefore := common.BalanceOf(tokenIn, lo.Address())
	id := lo.CreateOrder(cross(rlm), tokenIn, tokenOut, making, taking, slippageBps, expiresAt, tokenIn)
	o := lo.GetOrder(id)
	Ok(o != nil, "created order must remain indexed")

	ownerAfter := common.BalanceOf(tokenIn, owner)
	Eq(owner, o.Owner())
	Eq(ownerBefore-making, ownerAfter)
	Eq(escrowBefore+making, common.BalanceOf(tokenIn, lo.Address()))
	Info("CreateOrder by " + Name(o.Owner()))
	Detail("input", ufmt.Sprintf("%s -> %s, deposit %s, minimum output %s", symbol(tokenIn), symbol(tokenOut), Amount(making, tokenIn), Amount(taking, tokenOut)))
	Detail("debited", Amount(ownerBefore-ownerAfter, tokenIn)+" from "+Name(owner))
	PrintOrder(id)
	printCustody(tokenIn, tokenOut)

	return id
}

// Execute performs a single-pool fill and logs measured payouts and the cumulative execution fee.
// Expected rejections call the contract directly, so inspection cannot mask their error.
func Execute(_ int, rlm realm, id uint64, maxAmountIn int64, poolFee uint32, sqrtPriceLimitX96 string) (int64, int64) {
	o := lo.GetOrder(id)
	Ok(o != nil, "successful execution requires a live order")
	ownerIn := common.BalanceOf(o.TokenIn(), o.Owner())
	ownerOut := common.BalanceOf(o.TokenOut(), o.Owner())

	input, poolOutput := lo.ExecuteOrder(cross(rlm), id, maxAmountIn, poolFee, sqrtPriceLimitX96)
	totalPoolOutput := o.GrossOutput() + poolOutput
	totalFee := FeeFor(totalPoolOutput, o.ExecutionFeeRate())
	fee := totalFee - o.ExecutionFee()
	refund := common.BalanceOf(o.TokenIn(), o.Owner()) - ownerIn

	remaining := int64(0)
	if after := lo.GetOrder(id); after != nil {
		remaining = after.RemainingInput()
	}

	paid := common.BalanceOf(o.TokenOut(), o.Owner()) - ownerOut

	Eq(poolOutput-fee, paid)
	Eq(int64(0), refund)
	Eq(o.RemainingInput(), input+refund+remaining)
	Info(ufmt.Sprintf("ExecuteOrder #%d by %s", id, Name(rlm.Address())))
	Detail("input", ufmt.Sprintf("cap %s, route %s, sqrt price limit %s", Amount(maxAmountIn, o.TokenIn()), o.TokenIn()+":"+o.TokenOut()+":"+ufmt.Sprintf("%d", poolFee), sqrtPriceLimitX96))
	Detail("fill", ufmt.Sprintf("sold %s, pool output %s, execution fee %s", Amount(input, o.TokenIn()), Amount(poolOutput, o.TokenOut()), Amount(fee, o.TokenOut())))
	Detail("owner", ufmt.Sprintf("paid %s to %s, input refund %s", Amount(paid, o.TokenOut()), Name(o.Owner()), Amount(refund, o.TokenIn())))
	Detail("total", ufmt.Sprintf("filled %s, pool output %s, execution fee %s, remaining %s",
		Amount(o.FilledInput()+input, o.TokenIn()), Amount(totalPoolOutput, o.TokenOut()), Amount(totalFee, o.TokenOut()), Amount(remaining, o.TokenIn())))
	PrintOrder(id)
	printCustody(o.TokenIn(), o.TokenOut())

	return input, poolOutput
}

func Cancel(_ int, rlm realm, id uint64) int64 {
	o := lo.GetOrder(id)
	Ok(o != nil, "successful cancellation requires a live order")
	ownerIn := common.BalanceOf(o.TokenIn(), o.Owner())
	escrowIn := common.BalanceOf(o.TokenIn(), lo.Address())

	refund := lo.CancelOrder(cross(rlm), id)
	Eq(o.RemainingInput(), refund)
	Eq(ownerIn+refund, common.BalanceOf(o.TokenIn(), o.Owner()))
	Eq(escrowIn-refund, common.BalanceOf(o.TokenIn(), lo.Address()))
	Info(ufmt.Sprintf("CancelOrder #%d by %s", id, Name(o.Owner())))
	Detail("refund", Amount(refund, o.TokenIn()))
	Detail("settled", ufmt.Sprintf("previously filled %s, gross %s, execution fee %s",
		Amount(o.FilledInput(), o.TokenIn()), Amount(o.GrossOutput(), o.TokenOut()), Amount(o.ExecutionFee(), o.TokenOut())))
	PrintOrder(id)
	printCustody(o.TokenIn(), o.TokenOut())

	return refund
}

func Cleanup(_ int, rlm realm, afterID uint64, maxCount int) (int, uint64) {
	count, cursor := lo.CleanupExpiredOrders(cross(rlm), afterID, maxCount)
	Info("CleanupExpiredOrders by " + Name(rlm.Address()))
	Detail("input", ufmt.Sprintf("after order #%d, requested %d orders", afterID, maxCount))
	Detail("result", ufmt.Sprintf("%d orders refunded, next cursor %d", count, cursor))
	printIndexes()
	PrintEscrow()

	return count, cursor
}
