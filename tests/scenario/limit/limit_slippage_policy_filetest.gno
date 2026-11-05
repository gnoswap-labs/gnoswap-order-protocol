// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/order/limit/impl/v1"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	governance := access.MustGetAddress(prbac.ROLE_GOVERNANCE.String())
	owner := testutils.TestAddress("slippage-owner")

	const (
		input  = "gno.land/r/onbloc/foo.FOO"
		output = "gno.land/r/onbloc/bar.BAR"
	)

	testing.SetRealm(testing.NewUserRealm(admin))
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, input, owner, 10_000_000)
	h.Fund(0, cur, output, owner, 10_000_000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, owner)
	lo.SetExecutionFeeRate(cross(cur), 0)
	h.Eq(int64(1000), lo.GetConfig().MaxSlippageBps())

	testing.SetRealm(testing.NewUserRealm(owner))
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), 10_000)

	expiresAt := time.Now().Unix() + 3600

	expectSlippageAbort(cur, "max 10.00% (1000 bps), got 1001 bps", func() {
		lo.CreateOrder(cross(cur), input, output, 1000, 1100, 1001, expiresAt)
	})
	expectSlippageAbort(cur, "unauthorized", func() { lo.SetMaxSlippageBps(cross(cur), 2000) })

	testing.SetRealm(testing.NewUserRealm(admin))
	lo.SetMaxSlippageBps(cross(cur), 2000)

	for _, invalid := range []int64{-1, 10001} {
		expectSlippageAbort(cur, "[GNOSWAP-ORDER-LIMIT-021]", func() { lo.SetMaxSlippageBps(cross(cur), invalid) })
		h.Eq(int64(2000), lo.GetConfig().MaxSlippageBps())
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	balance, allowance := foo.BalanceOf(owner), foo.Allowance(owner, lo.Address())

	expectSlippageAbort(cur, "max 20.00% (2000 bps), got 2001 bps", func() {
		lo.CreateOrder(cross(cur), input, output, 1000, 1100, 2001, expiresAt)
	})
	h.Eq(balance, foo.BalanceOf(owner))
	h.Eq(allowance, foo.Allowance(owner, lo.Address()))
	oldID := lo.CreateOrder(cross(cur), input, output, 1000, 1100, 2000, expiresAt)
	h.Eq(uint64(1), oldID)

	// Lowering the cap does not rewrite orders, including across upgrades.
	testing.SetRealm(testing.NewUserRealm(governance))
	lo.SetMaxSlippageBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(admin))
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v1")
	h.Eq(int64(0), lo.GetConfig().MaxSlippageBps())
	h.Eq(int64(2000), lo.GetOrder(oldID).SlippageBps())

	testing.SetRealm(testing.NewUserRealm(owner))
	expectSlippageAbort(cur, "max 0.00% (0 bps), got 1 bps", func() {
		lo.CreateOrder(cross(cur), input, output, 1000, 1100, 1, expiresAt)
	})
	newID := lo.CreateOrder(cross(cur), input, output, 1000, 1100, 0, expiresAt)
	h.Eq(oldID+1, newID)

	beforeOutput := bar.BalanceOf(owner)
	actualInput, actualOutput := lo.ExecuteOrder(cross(cur), oldID, 1000, input+":"+output+":500", "100")
	h.Eq(int64(1000), actualInput)
	h.Ok(actualOutput >= 880 && actualOutput < 1100, "existing order still fills at its original slippage")
	h.Eq(beforeOutput+actualOutput, bar.BalanceOf(owner))
	h.Eq(true, lo.GetOrder(oldID) == nil)

	minimum, err := lo.GetOrder(newID).MinimumUserOutput(1000)
	h.Ok(err == nil, "new zero-slippage order has a valid minimum")
	h.Eq(int64(1100), minimum)
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), newID))

	testing.SetRealm(testing.NewUserRealm(admin))
	lo.SetMaxSlippageBps(cross(cur), 10000)
	testing.SetRealm(testing.NewUserRealm(owner))

	boundaryID := lo.CreateOrder(cross(cur), input, output, 1000, 1100, 10000, expiresAt)
	h.Eq(int64(10000), lo.GetOrder(boundaryID).SlippageBps())
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), boundaryID))

	for _, diagnostic := range []struct {
		cap     int64
		message string
	}{
		{cap: 1, message: "max 0.01% (1 bps), got -1 bps"},
		{cap: 2001, message: "max 20.01% (2001 bps), got -1 bps"},
		{cap: 9999, message: "max 99.99% (9999 bps), got -1 bps"},
		{cap: 10000, message: "max 100.00% (10000 bps), got -1 bps"},
	} {
		testing.SetRealm(testing.NewUserRealm(admin))
		lo.SetMaxSlippageBps(cross(cur), diagnostic.cap)
		testing.SetRealm(testing.NewUserRealm(owner))
		expectSlippageAbort(cur, diagnostic.message, func() {
			lo.CreateOrder(cross(cur), input, output, 1000, 1100, -1, expiresAt)
		})
	}

	println("slippage cap controls new orders; existing orders retain executable terms across upgrades")
}

func expectSlippageAbort(cur realm, message string, call func()) {
	if !uassert.AbortsContains(&testing.T{}, cur, message, call) {
		panic("expected rejection: " + message)
	}
}

// Output:
// slippage cap controls new orders; existing orders retain executable terms across upgrades
