// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	aliceAddr       = testutils.TestAddress("pending-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("pending-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

var (
	firstOrderID       uint64
	secondOrderID      uint64
	aliceFooBefore     int64
	aliceBarBefore     int64
	inputEscrowBefore  int64
	outputEscrowBefore int64
	routeArr           string
	feeRate            int64
	firstOutput        int64
	firstFee           int64
)

func main(cur realm) {
	setupPendingFeeFlush(cur)
	scenarioConfigureHaltedFee(cur)
	scenarioAccruePendingFee(cur)
	scenarioCancelPreservingFee(cur)
	scenarioFlushPendingFee(cur)
	println("[SCENARIO] done")
}

func setupPendingFeeFlush(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "Alice")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(protocolFeeAddr, "ProtocolFee")
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
}

func scenarioConfigureHaltedFee(cur realm) {
	println("[SCENARIO] 1. Admin halts ProtocolFee collection and configures the execution fee")
	testing.SetRealm(adminRealm)
	router.SetSwapFee(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.PrintConfig()
	println()
}

func scenarioAccruePendingFee(cur realm) {
	println("[SCENARIO] 2. Alice partially fills an order while fee collection is halted")
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	inputEscrowBefore = foo.BalanceOf(lo.Address())
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	firstOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), firstOrderID)
	testing.SetRealm(keeperRealm)

	routeArr = fooPath + ":" + barPath + ":500"
	feeRate = lo.GetOrder(firstOrderID).ExecutionFeeRate()
	firstInput, output := h.Execute(0, cur, firstOrderID, 400, routeArr, "100")
	firstOutput = output
	firstFee = h.FeeFor(firstOutput, feeRate)
	h.Eq(int64(400), firstInput)
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	println()
}

func scenarioCancelPreservingFee(cur realm) {
	println("[SCENARIO] 3. Cancelling the order removes principal but preserves its pending fee")
	testing.SetRealm(aliceRealm)

	refundIn := h.Cancel(0, cur, firstOrderID)
	h.Eq(int64(600), refundIn)
	h.Eq(true, lo.GetOrder(firstOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, firstOrderID)))
	h.Eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	println()
}

func scenarioFlushPendingFee(cur realm) {
	println("[SCENARIO] 4. A later fill flushes the pending fee exactly once")
	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeRate(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	h.PrintConfig()
	testing.SetRealm(aliceRealm)

	secondOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(2), secondOrderID)
	h.Eq(int64(0), lo.GetOrder(secondOrderID).ExecutionFeeRate())
	h.Eq(firstFee, lo.GetPendingExecutionFeeAmount(barPath))
	testing.SetRealm(keeperRealm)

	protocolFeeBarBeforeFlush := bar.BalanceOf(protocolFeeAddr)
	pendingBeforeFlush := lo.GetPendingExecutionFeeAmount(barPath)
	secondInput, secondOutput := h.Execute(0, cur, secondOrderID, 1000, routeArr, "100")
	h.Eq(int64(1000), secondInput)
	h.Eq(aliceFooBefore-1400, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+firstOutput-firstFee+secondOutput, bar.BalanceOf(aliceAddr))
	h.Eq(pendingBeforeFlush, bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush)
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(secondOrderID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("The next zero-fee fill forwards the pending fee exactly once")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush)
	println()
}

// Output:
// [SCENARIO] 1. Admin halts ProtocolFee collection and configures the execution fee
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 2. Alice partially fills an order while fee collection is halted
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 400 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 400 FOO, gross 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to Alice, input refund 0 FOO
//     total   : filled 400 FOO, gross 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #1 by Alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
//
// [SCENARIO] 3. Cancelling the order removes principal but preserves its pending fee
// [INFO] CancelOrder #1 by Alice
//     refund  : 600 FOO
//     settled : previously filled 400 FOO, gross 398 BAR, execution fee 1 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
//
// [SCENARIO] 4. A later fill flushes the pending fee exactly once
// [INFO] Limit configuration
//     fees    : execution fee 0 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 100 orders examined per page
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #2 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 0 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] ExecuteOrder #2 by keeper
//     input   : requested 1000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 1000 FOO, gross 998 BAR, execution fee 0 BAR
//     owner   : paid 998 BAR to Alice, input refund 0 FOO
//     total   : filled 1000 FOO, gross 998 BAR, execution fee 0 BAR, remaining 0 FOO
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] The next zero-fee fill forwards the pending fee exactly once
//     ProtocolFee BAR delta: 1
//
// [SCENARIO] done
