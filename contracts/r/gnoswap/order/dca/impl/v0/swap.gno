package impl

import (
	"strconv"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/pool"
)

// Sqrt price limits that never bind: a round sells its whole input.
const (
	minSqrtRatioPlusOne  = "4295128740"
	maxSqrtRatioMinusOne = "1461446703485210103287273052203988822378723970341"
)

// swapDirection returns the pool direction of selling inputToken for
// outputToken: the pool's token order and the price limit that never binds.
func swapDirection(inputToken string, outputToken string) (zeroForOne bool, token0 string, token1 string, priceLimit string) {
	if inputToken < outputToken {
		return true, inputToken, outputToken, minSqrtRatioPlusOne
	}

	return false, outputToken, inputToken, maxSqrtRatioMinusOne
}

// swapExactIn sells amountIn on the pair's pool of fee tier fee and returns
// the output received by this realm.
//
// The pool sends the output first, then calls the swap callback, which pays
// the input from the escrow with an allowance the escrow grants this
// implementation realm for the swap only.
// The pool result is checked against the realm's balance changes:
// the whole input must be sold, and the output must reach amountOutMin
// (0 disables it).
func swapExactIn(_ int, rlm realm, group *pdca.Group, fee uint32, amountIn int64, amountOutMin int64) (int64, error) {
	escrowAddress := rlm.Address()
	inputToken := group.InputToken()
	outputToken := group.OutputToken()
	zeroForOne, token0, token1, priceLimit := swapDirection(inputToken, outputToken)

	inputBalanceBefore := common.BalanceOf(inputToken, escrowAddress)
	outputBalanceBefore := common.BalanceOf(outputToken, escrowAddress)

	common.SafeGRC20Approve(0, rlm, inputToken, implAddress, amountIn)

	amount0, amount1 := pool.Swap(
		cross(rlm),
		token0,
		token1,
		fee,
		escrowAddress,
		zeroForOne,
		strconv.FormatInt(amountIn, 10),
		priceLimit,
		func(cur realm, amount0Delta, amount1Delta int64, _ *pool.CallbackMarker) error {
			// Only the pool may pull the input of this swap.
			access.AssertIsPool(cur.Previous().Address())

			owedAmount := amount0Delta
			if !zeroForOne {
				owedAmount = amount1Delta
			}

			if owedAmount <= 0 || owedAmount > amountIn {
				return makeErrorWithDetails(
					errInvalidSwapCallback,
					ufmt.Sprintf("owed(%d) amountIn(%d)", owedAmount, amountIn),
				)
			}

			// The escrow approved this realm for the round input only.
			common.SafeGRC20TransferFrom(0, cur, inputToken, escrowAddress, access.MustGetAddress(prbac.ROLE_POOL.String()), owedAmount)

			return nil
		},
	)

	// Never leave an allowance on escrowed funds.
	common.SafeGRC20Approve(0, rlm, inputToken, implAddress, 0)

	// Pool deltas: positive is owed to the pool, negative is sent out.
	poolAmountIn, poolAmountOut := amount0, amount1
	if !zeroForOne {
		poolAmountIn, poolAmountOut = amount1, amount0
	}

	spentAmount := inputBalanceBefore - common.BalanceOf(inputToken, escrowAddress)
	receivedAmount := common.BalanceOf(outputToken, escrowAddress) - outputBalanceBefore

	poolInDelta, err := strconv.ParseInt(poolAmountIn, 10, 64)
	if err != nil || spentAmount != amountIn || poolInDelta != amountIn {
		return 0, makeErrorWithDetails(
			errSwapMismatch,
			ufmt.Sprintf("input spent(%d) pool(%s) expected(%d)", spentAmount, poolAmountIn, amountIn),
		)
	}

	poolOutDelta, err := strconv.ParseInt(poolAmountOut, 10, 64)
	if err != nil || receivedAmount < 0 || poolOutDelta != -receivedAmount {
		return 0, makeErrorWithDetails(
			errSwapMismatch,
			ufmt.Sprintf("output received(%d) pool(%s)", receivedAmount, poolAmountOut),
		)
	}

	if receivedAmount < amountOutMin {
		return 0, makeErrorWithDetails(
			errInsufficientSwapOutput,
			ufmt.Sprintf("output(%d) amountOutMin(%d)", receivedAmount, amountOutMin),
		)
	}

	return receivedAmount, nil
}
