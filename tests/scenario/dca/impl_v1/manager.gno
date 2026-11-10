package impl

import (
	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/order/keeper"
)

// Manager settings.
//
// The DCA manager (DCAManagerRole at deployment, admin and governance too)
// sets, from an off-chain oracle price:
//   - the minimum input per execution of each token, so a new order is worth
//     at least a set value per round whatever the token's decimals; it applies
//     on top of the global minimum (Config.MinAmountPerExecution) and only to
//     new orders

// SetTokenMinAmountPerExecution sets the minimum input per execution of new
// orders selling tokenPath; 0 removes it, leaving the global minimum.
func (d *dcaOrderImpl) SetTokenMinAmountPerExecution(_ int, rlm realm, tokenPath string, minAmountPerExecution int64) {
	prev := d.assertIsManagerCall(0, rlm, keeper.SelectorSetTokenMinAmountPerExecution)

	if minAmountPerExecution < 0 {
		panic(makeErrorWithDetails(
			errInvalidConfig,
			ufmt.Sprintf("minAmountPerExecution(%d) must not be negative", minAmountPerExecution),
		).Error())
	}

	tokenMinAmounts := d.store.GetTokenMinAmountsPerExecution()
	previousMinAmountPerExecution := getTokenMinAmountPerExecution(d.store, tokenPath)

	if minAmountPerExecution == 0 {
		tokenMinAmounts.Remove(tokenPath)
	} else {
		if err := common.IsRegistered(tokenPath); err != nil {
			panic(makeErrorWithDetails(errInvalidToken, ufmt.Sprintf("tokenPath(%s): %s", tokenPath, err.Error())).Error())
		}

		tokenMinAmounts.Set(tokenPath, minAmountPerExecution)
	}

	emitTokenMinAmountPerExecutionUpdated(prev.Address(), prev.PkgPath(), tokenPath, previousMinAmountPerExecution, minAmountPerExecution)
}

// getTokenMinAmountPerExecution returns the minimum input per execution set
// for tokenPath, or 0 if none is set.
func getTokenMinAmountPerExecution(s pdca.IDCAOrderStore, tokenPath string) int64 {
	value := s.GetTokenMinAmountsPerExecution().Get(tokenPath)
	if value == nil {
		return 0
	}

	return value.(int64)
}

// minAmountPerExecution returns the minimum input per execution of a new order
// selling tokenPath: the larger of the global and the token minimum.
func (d *dcaOrderImpl) minAmountPerExecution(tokenPath string) int64 {
	minAmount := d.store.GetConfig().MinAmountPerExecution()

	if tokenMinAmount := getTokenMinAmountPerExecution(d.store, tokenPath); tokenMinAmount > minAmount {
		return tokenMinAmount
	}

	return minAmount
}
