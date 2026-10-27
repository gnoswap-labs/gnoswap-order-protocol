// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	"gno.land/r/gnoswap/position"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

var t = &testing.T{}

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice := testutils.TestAddress("limit-owner")
	bob := testutils.TestAddress("limit-executor")
	outsider := testutils.TestAddress("limit-outsider")
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	tokenIn := "gno.land/r/onbloc/foo.FOO"
	tokenOut := "gno.land/r/onbloc/bar.BAR"
	routePath := tokenIn + ":" + tokenOut + ":500"
	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)
	inputBefore := foo.BalanceOf(alice)
	outputBefore := bar.BalanceOf(alice)
	id := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)

	// An execute halt stops fills, but not deposits or owner refunds.
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(cur, halt.OperationExecute, func() { lo.ExecuteOrder(cross(cur), id, 100, routePath, "100") })
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	eq(outputBefore, bar.BalanceOf(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	eq(int64(1000), lo.CancelOrder(cross(cur), id))
	eq(inputBefore, foo.BalanceOf(alice))
	id = lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)

	// A withdraw halt also stops new escrow and selling existing escrow.
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(cur, halt.OperationWithdraw, func() { lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600) })
	aborts(cur, halt.OperationWithdraw, func() { lo.CancelOrder(cross(cur), id) })
	aborts(cur, halt.OperationWithdraw, func() { lo.CleanupExpiredOrders(cross(cur), 0, 10) })
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(cur, halt.OperationWithdraw, func() { lo.ExecuteOrder(cross(cur), id, 400, routePath, "100") })
	eq(2, lo.GetOrders().Size())
	eq(int64(0), lo.GetOrder(id).FilledInput())
	eq(int64(0), lo.GetOrder(id).RefundedInput())
	eq(inputBefore-1000, foo.BalanceOf(alice))
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	eq(outputBefore, bar.BalanceOf(alice))

	// Recovery administration and reads remain available while withdrawals stop.
	testing.SetRealm(testing.NewUserRealm(admin))
	lo.SetExecutionFeeBps(cross(cur), 20)
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	eq(int64(20), lo.GetConfig().ExecutionFeeBps())
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
	testing.SetRealm(testing.NewUserRealm(bob))
	in, out := lo.ExecuteOrder(cross(cur), id, 400, routePath, "100")
	eq(int64(400), in)
	eq(outputBefore+out-out*50/10000, bar.BalanceOf(alice))
	eq(int64(400), lo.GetOrder(id).FilledInput())
	testing.SetRealm(testing.NewUserRealm(alice))
	eq(int64(600), lo.CancelOrder(cross(cur), id))
	eq(inputBefore-400, foo.BalanceOf(alice))

	// Global switches have the same semantics and leave an expired refund pending.
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, true)
	testing.SetRealm(testing.NewUserRealm(alice))
	expiringID := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+300)
	refundableID := lo.CreateOrder(cross(cur), tokenIn, tokenOut, 100, 90, 0, time.Now().Unix()+3600)
	eq(int64(100), lo.CancelOrder(cross(cur), refundableID))
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(cur, halt.OperationExecute, func() { lo.ExecuteOrder(cross(cur), expiringID, 100, routePath, "100") })
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, true)
	testing.SkipHeights(61)
	testing.SetRealm(testing.NewUserRealm(alice))
	aborts(cur, halt.OperationWithdraw, func() { lo.CreateOrder(cross(cur), tokenIn, tokenOut, 100, 90, 0, time.Now().Unix()+3600) })
	aborts(cur, halt.OperationWithdraw, func() { lo.CancelOrder(cross(cur), expiringID) })
	testing.SetRealm(testing.NewUserRealm(outsider))
	aborts(cur, halt.OperationWithdraw, func() { lo.CleanupExpiredOrders(cross(cur), 0, 10) })
	eq("ACTIVE", lo.GetOrder(expiringID).Status().String())
	eq(int64(0), lo.GetOrder(expiringID).RefundedInput())
	eq(inputBefore-1400, foo.BalanceOf(alice))
	eq(int64(1000), foo.BalanceOf(lo.Address()))
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false)
	testing.SetRealm(testing.NewUserRealm(outsider))
	expired, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	eq(1, expired)
	eq(uint64(0), cursor)
	eq("EXPIRED", lo.GetOrder(expiringID).Status().String())
	eq(inputBefore-400, foo.BalanceOf(alice))
	eq(int64(0), foo.BalanceOf(lo.Address()))

	// DCA-specific switches do not prevent limit deposits, fills or payouts.
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, true)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationWithdraw, true)
	testing.SetRealm(testing.NewUserRealm(alice))
	id = lo.CreateOrder(cross(cur), tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	outputBefore = bar.BalanceOf(alice)
	testing.SetRealm(testing.NewUserRealm(bob))
	in, out = lo.ExecuteOrder(cross(cur), id, 1000, routePath, "100")
	eq(int64(1000), in)
	eq(outputBefore+out-out*20/10000, bar.BalanceOf(alice))
	eq("EXECUTED", lo.GetOrder(id).Status().String())
	eq(inputBefore-1400, foo.BalanceOf(alice))
	eq(int64(0), foo.BalanceOf(lo.Address()))
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, operation string, fn func()) {
	if !uassert.AbortsContains(t, cur, "[GNOSWAP-ORDER-LIMIT-027]", fn) {
		panic("expected halt rejection for " + operation)
	}
}
