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

	"gno.land/r/gnoswap/access/v1"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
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
	aliceAddr       = testutils.TestAddress("partial-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("partial-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

var (
	orderID              uint64
	aliceFooBefore       int64
	aliceBarBefore       int64
	protocolFeeBarBefore int64
	keeperBarBefore      int64
	inputEscrowBefore    int64
	outputEscrowBefore   int64
	routeArr             string
	feeRate              int64
	firstOutput          int64
	firstFee             int64
	totalOutput          int64
	totalFee             int64
	secondFee            int64
)

func main(cur realm) {
	setupPartialCancel(cur)
	scenarioCreateEscrow(cur)
	scenarioFirstPartialFill(cur)
	scenarioHaltedFeeFill(cur)
	scenarioCancelAndRejectRetries(cur)
	println("[SCENARIO] done")
}

func setupPartialCancel(cur realm) {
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
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.PrintConfig()
}

func scenarioCreateEscrow(cur realm) {
	println("[SCENARIO] 1. Alice creates a 1000 FOO order and escrows its full principal")
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore = bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore = bar.BalanceOf(keeperAddr)
	inputEscrowBefore = foo.BalanceOf(lo.Address())
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	orderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	testing.SetRealm(keeperRealm)
	println()
}

func scenarioFirstPartialFill(cur realm) {
	println("[SCENARIO] 2. The first partial fill records cumulative input, output, and fee")

	routeArr = fooPath + ":" + barPath + ":500"
	feeRate = lo.GetOrder(orderID).ExecutionFeeRate()
	firstInput, output := h.Execute(0, cur, orderID, 400, routeArr, "0")
	firstOutput = output
	firstFee = h.FeeFor(firstOutput, feeRate)

	h.Eq(int64(400), firstInput)

	if firstFee <= 0 {
		panic("first partial fill must produce a fee")
	}

	h.Eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	h.Eq(firstFee, lo.GetOrder(orderID).ExecutionFee())

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+firstFee {
		panic("protocol_fee must receive the first Limit execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 600)
	h.Info("First partial fee is forwarded without paying the keeper")
	h.Detail("ProtocolFee BAR delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore)
	h.Detail("Keeper BAR delta", bar.BalanceOf(keeperAddr)-keeperBarBefore)
	println()
}

func scenarioHaltedFeeFill(cur realm) {
	println("[SCENARIO] 3. With ProtocolFee collection halted, the next fill leaves its incremental fee pending")
	testing.SetRealm(adminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(keeperRealm)

	secondInput, secondOutput := h.Execute(0, cur, orderID, 300, routeArr, "0")
	totalOutput = firstOutput + secondOutput
	totalFee = h.FeeFor(totalOutput, feeRate)
	secondFee = totalFee - firstFee

	h.Eq(int64(300), secondInput)

	if secondFee <= 0 {
		panic("halted partial fill must produce an incremental fee")
	}

	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(totalFee, lo.GetOrder(orderID).ExecutionFee())
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 300)
	h.Eq(int64(50), lo.GetOrder(orderID).ExecutionFeeRate())
	h.Detail("Pending BAR fee", lo.GetPendingExecutionFeeAmount(barPath))
	println()
}

func scenarioCancelAndRejectRetries(cur realm) {
	println("[SCENARIO] 4. Alice cancels the remaining principal; deleted-order retries cannot settle twice")
	testing.SetRealm(aliceRealm)

	orderSnapshot := *lo.GetOrder(orderID)
	refundIn := h.Cancel(0, cur, orderID)
	h.Eq(int64(300), refundIn)
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 700, 0)
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(int64(700), orderSnapshot.FilledInput())
	h.Eq(int64(0), orderSnapshot.RefundedInput())
	h.Eq(int64(300), orderSnapshot.RemainingInput())
	h.Eq(totalOutput, orderSnapshot.GrossOutput())
	h.Eq(totalFee, orderSnapshot.ExecutionFee())
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	testing.SetRealm(keeperRealm)

	protocolFeeAfterCancel := bar.BalanceOf(protocolFeeAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 100, routeArr, "0")
	})
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	h.Eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeAfterCancel, bar.BalanceOf(protocolFeeAddr))
	h.Eq(secondFee, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(outputEscrowBefore+secondFee, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("Deleted-order retries leave the pending fee and settlement state unchanged")
	h.Detail("Pending BAR fee", lo.GetPendingExecutionFeeAmount(barPath))
	h.Detail("Order indexes", lo.GetOrders().Size())
	h.PrintEscrow()
	println()
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. Alice creates a 1000 FOO order and escrows its full principal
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
//
// [SCENARIO] 2. The first partial fill records cumulative input, output, and fee
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to Alice, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #1 by Alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] First partial fee is forwarded without paying the keeper
//     ProtocolFee BAR delta: 1
//     Keeper BAR delta: 0
//
// [SCENARIO] 3. With ProtocolFee collection halted, the next fill leaves its incremental fee pending
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 300 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 300 FOO, pool output 298 BAR, execution fee 2 BAR
//     owner   : paid 296 BAR to Alice, input refund 0 FOO
//     total   : filled 700 FOO, pool output 696 BAR, execution fee 3 BAR, remaining 300 FOO
//     order   : #1 by Alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 700 FOO, refunded 0 FOO, remaining 300 FOO
//     output  : gross 696 BAR, execution fee 3 BAR, owner net 693 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 300 FOO, 2 BAR
//     pending : 0 FOO / 2 BAR execution fees
//     Pending BAR fee: 2
//
// [SCENARIO] 4. Alice cancels the remaining principal; deleted-order retries cannot settle twice
// [INFO] CancelOrder #1 by Alice
//     refund  : 300 FOO
//     settled : previously filled 700 FOO, gross 696 BAR, execution fee 3 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 2 BAR
//     pending : 0 FOO / 2 BAR execution fees
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] Deleted-order retries leave the pending fee and settlement state unchanged
//     Pending BAR fee: 2
//     Order indexes: 0
//     escrow  : 0 FOO, 2 BAR
//     pending : 0 FOO / 2 BAR execution fees
//
// [SCENARIO] done
