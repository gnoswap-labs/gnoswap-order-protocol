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
	alice              address
	bob                address
	protocolFeeAddr    address
	routerAddr         address
	orderID            uint64
	ownerOutputBefore  int64
	executionFeeRate   int64
	firstFillOutput    int64
	firstFillFee       int64
	protocolFeeBefore  int64
	outputEscrowBefore int64
)

func main(cur realm) {
	setup(cur)
	createOrder(cur)
	fillWithOriginalKeeper(cur)
	remapSelector(cur)
	fillWithBackupRole(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	admin = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice = testutils.TestAddress("limit-owner")
	bob = testutils.TestAddress("limit-executor")
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	routerAddr = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())

	h.RegisterName(admin, "admin")
	h.RegisterName(alice, "alice")
	h.RegisterName(bob, "bob")

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, bob)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, alice)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), 100)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Eq(int64(100), lo.GetConfig().ExecutionFeeRate())
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), tokenIn, tokenOut, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), alice, 10000000)
	bar.Transfer(cross(cur), alice, 10000000)

	testing.SetRealm(testing.NewUserRealm(alice))
	foo.Approve(cross(cur), poolAddr, approve)
	bar.Approve(cross(cur), poolAddr, approve)
	position.Mint(cross(cur), tokenIn, tokenOut, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, alice, "")
	foo.Approve(cross(cur), lo.Address(), approve)

	println()
}

func createOrder(cur realm) {
	println("[SCENARIO] 1. Create an order under the original Limit keeper mapping")

	ownerOutputBefore = bar.BalanceOf(alice)
	orderID = h.Create(0, cur, tokenIn, tokenOut, 1000, 900, 0, time.Now().Unix()+3600)
	executionFeeRate = lo.GetOrder(orderID).ExecutionFeeRate()
	h.Eq(int64(100), executionFeeRate)

	println()
}

func fillWithOriginalKeeper(cur realm) {
	println("[SCENARIO] 2. The original keeper role fills part of the existing order")

	testing.SetRealm(testing.NewUserRealm(alice))

	before := *lo.GetOrder(orderID)
	protocolFeeBefore = bar.BalanceOf(protocolFeeAddr)
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	in1, out1 := h.Execute(0, cur, orderID, 200, routePath, "0")
	firstFillFee = h.FeeFor(before.GrossOutput()+out1, before.ExecutionFeeRate()) - before.ExecutionFee()
	h.Ok(firstFillFee > 0, "original keeper role fill must charge a positive execution fee")
	h.Eq(int64(200), in1)
	h.Eq(ownerOutputBefore+out1-firstFillFee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+firstFillFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(800), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))

	firstFillOutput = out1

	println()
}

func remapSelector(cur realm) {
	println("[SCENARIO] 3. Remapping the selector rejects the old role before backup-role fills")

	testing.SetRealm(testing.NewUserRealm(admin))

	backup := keeper.AddRole(cross(cur), "LIMIT_BACKUP_KEEPER")
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, backup)
	keeper.GrantRole(cross(cur), backup, bob)

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 200, routePath, "0")
	})
	h.Eq(int64(200), lo.GetOrder(orderID).FilledInput())
	h.Eq(ownerOutputBefore+firstFillOutput-firstFillFee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+firstFillFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(800), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Info("Alice's original Limit role was rejected after selector remapping")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBefore)
	h.Detail("selector role", "LIMIT_BACKUP_KEEPER")
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println()
}

func fillWithBackupRole(cur realm) {
	println("[SCENARIO] 4. The remapped backup role continues filling the same order")

	testing.SetRealm(testing.NewUserRealm(bob))

	before := *lo.GetOrder(orderID)
	in2, out2 := h.Execute(0, cur, orderID, 200, routePath, "0")
	gross := before.GrossOutput() + out2
	cumulativeFee := h.FeeFor(gross, before.ExecutionFeeRate())
	secondFee := cumulativeFee - before.ExecutionFee()
	h.Ok(secondFee > 0, "backup keeper fill must charge its cumulative fee delta")
	h.Eq(int64(200), in2)
	h.Eq(int64(400), lo.GetOrder(orderID).FilledInput())
	h.Eq(ownerOutputBefore+gross-cumulativeFee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+cumulativeFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(tokenOut))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Info("backup role continued filling the same order")
	h.Detail("active selector role", "LIMIT_BACKUP_KEEPER")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBefore)

	println()
}

// Output:
//
// [SCENARIO] 1. Create an order under the original Limit keeper mapping
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. The original keeper role fills part of the existing order
// [INFO] ExecuteOrderSingle #1 by alice
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 1 BAR
//     owner   : paid 197 BAR to alice, input refund 0 FOO
//     total   : filled 200 FOO, pool output 198 BAR, execution fee 1 BAR, remaining 800 FOO
//     order   : #1 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 200 FOO, refunded 0 FOO, remaining 800 FOO
//     output  : gross 198 BAR, execution fee 1 BAR, owner net 197 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 800 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Remapping the selector rejects the old role before backup-role fills
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [INFO] Alice's original Limit role was rejected after selector remapping
//     ProtocolFee BAR delta: 1
//     selector role: LIMIT_BACKUP_KEEPER
//     order   : #1 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 200 FOO, refunded 0 FOO, remaining 800 FOO
//     output  : gross 198 BAR, execution fee 1 BAR, owner net 197 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 800 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. The remapped backup role continues filling the same order
// [INFO] ExecuteOrderSingle #1 by bob
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 2 BAR
//     owner   : paid 196 BAR to alice, input refund 0 FOO
//     total   : filled 400 FOO, pool output 396 BAR, execution fee 3 BAR, remaining 600 FOO
//     order   : #1 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 100 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 396 BAR, execution fee 3 BAR, owner net 393 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] backup role continued filling the same order
//     active selector role: LIMIT_BACKUP_KEEPER
//     ProtocolFee BAR delta: 3
//
// [SCENARIO] done
