package impl

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"

	dca "gno.land/r/gnoswap/order/dca"
)

func TestEscrowSwapCallbackRejectsTheImplementationRealm(cur realm, t *testing.T) {
	// This realm is current but is not the escrow: it cannot create a
	// callback that pays from the escrow.
	uassert.AbortsWithMessage(t, cur, dca.ErrSpoofedRealm, func() {
		dca.NewSwapCallback(0, cur, testFooPath, true, 100)
	})
}
