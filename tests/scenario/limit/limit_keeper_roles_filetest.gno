// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	"gno.land/r/gnoswap/position"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/router"
	_ "gno.land/r/gnoswap/router/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	tokenIn   = "gno.land/r/onbloc/foo.FOO"
	tokenOut  = "gno.land/r/onbloc/bar.BAR"
	routePath = tokenIn + ":" + tokenOut + ":500"
)

var (
	admin              address
	protocolFeeAddr    address
	routerAddr         address
	alice              address
	bob                address
	orderID            uint64
	ownerInputBefore   int64
	ownerOutputBefore  int64
	executionFeeRate   int64
	firstFillOutput    int64
	protocolFeeBefore  int64
	outputEscrowBefore int64
	firstFillFee       int64
)

func main(cur realm) {
	setup(cur)
	createOrder(cur)
	rejectUnauthorizedCallers(cur)
	fillWithLimitKeeper(cur)
	revokeAndRejectKeeper(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	admin = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice = testutils.TestAddress("limit-owner")
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	routerAddr = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	bob = testutils.TestAddress("limit-executor")
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())

	h.RegisterName(admin, "admin")
	h.RegisterName(alice, "owner")
	h.RegisterName(bob, "keeper")

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)

	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), 100)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Eq(int64(100), lo.GetConfig().ExecutionFeeRate())
	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)

	println()
}

func createOrder(cur realm) {
	println("[SCENARIO] 1. Create a 1000 FOO order with no authorized Limit keeper")

	ownerInputBefore = foo.BalanceOf(alice)
	ownerOutputBefore = bar.BalanceOf(alice)
	orderID = h.Create(0, cur, tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	executionFeeRate = lo.GetOrder(orderID).ExecutionFeeRate()

	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))

	println()
}

func rejectUnauthorizedCallers(cur realm) {
	println("[SCENARIO] 2. Ungranted and DCA-only callers are rejected without moving escrow")

	testing.SetRealm(testing.NewUserRealm(bob))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 200, routePath, "0")
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 200, routePath, "0")
	})
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetOrder(orderID).FilledInput())
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	h.Info("ungranted and DCA-only callers left the order untouched")
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println()
}

func fillWithLimitKeeper(cur realm) {
	println("[SCENARIO] 3. Granting the Limit keeper role permits a partial fill")

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	testing.SetRealm(testing.NewUserRealm(bob))

	before := *lo.GetOrder(orderID)
	protocolFeeBefore = bar.BalanceOf(protocolFeeAddr)
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	in, out := h.Execute(0, cur, orderID, 200, routePath, "0")
	fee := h.FeeFor(before.GrossOutput()+out, before.ExecutionFeeRate()) - before.ExecutionFee()
	h.Ok(fee > 0, "Limit keeper fill must charge a positive execution fee")
	h.Eq(int64(200), in)
	h.Eq(ownerOutputBefore+out-fee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+fee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(800), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))

	firstFillOutput = out
	firstFillFee = fee

	h.Info("Limit execution fee was forwarded exactly to ProtocolFee")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBefore)

	println()
}

func revokeAndRejectKeeper(cur realm) {
	println("[SCENARIO] 4. Revoking the role rejects later fills while preserving prior settlement")

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 200, routePath, "0")
	})
	h.Eq(ownerOutputBefore+firstFillOutput-firstFillFee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+firstFillFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Info("revoked keeper attempt preserved prior settlement and fee forwarding")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBefore)
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println()
}

// Output:
//
// [SCENARIO] 1. Create a 1000 FOO order with no authorized Limit keeper
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. Ungranted and DCA-only callers are rejected without moving escrow
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] ungranted and DCA-only callers left the order untouched
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Granting the Limit keeper role permits a partial fill
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to owner, input refund 0 FOO
//     total   : filled 200 FOO, pool output 198 BAR, execution fee 1 BAR, remaining 800 FOO
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 200 FOO, refunded 0 FOO, remaining 800 FOO
//     output  : gross 198 BAR, execution fee 1 BAR, owner net 197 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 800 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Limit execution fee was forwarded exactly to ProtocolFee
//     ProtocolFee BAR delta: 1
//
// [SCENARIO] 4. Revoking the role rejects later fills while preserving prior settlement
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] revoked keeper attempt preserved prior settlement and fee forwarding
//     ProtocolFee BAR delta: 1
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 200 FOO, refunded 0 FOO, remaining 800 FOO
//     output  : gross 198 BAR, execution fee 1 BAR, owner net 197 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 800 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
