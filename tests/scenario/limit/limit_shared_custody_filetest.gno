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
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	sharedFee500           uint32 = 500
	sharedExecutionFeeRate int64  = 50
	sharedMaxApprove       int64  = 9223372036854775806
	sharedFooPath                 = "gno.land/r/onbloc/foo.FOO"
	sharedBarPath                 = "gno.land/r/onbloc/bar.BAR"
)

var (
	sharedAdminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	sharedAdminRealm    = testing.NewUserRealm(sharedAdminAddr)
	sharedRouterAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	sharedProtocolAddr  = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	sharedAliceAddr     = testutils.TestAddress("alice-shared")
	sharedAliceRealm    = testing.NewUserRealm(sharedAliceAddr)
	sharedBobAddr       = testutils.TestAddress("bob-shared")
	sharedBobRealm      = testing.NewUserRealm(sharedBobAddr)
	sharedKeeperAddr    = testutils.TestAddress("keeper-shared")
	sharedKeeperRealm   = testing.NewUserRealm(sharedKeeperAddr)
)

type sharedCustodyState struct {
	aliceFooBefore, aliceBarBefore                    int64
	bobFooBefore, bobBarBefore                        int64
	keeperFooBefore, keeperBarBefore                  int64
	protocolFeeBarBefore, protocolFeeAccountingBefore int64
	fooEscrowBefore, barEscrowBefore                  int64
	aliceOrderID, bobOrderID                          uint64
	aliceFirstOutput, aliceFirstFee                   int64
	alicePartialSnapshot                              plimit.Order
}

func main(cur realm) {
	setupSharedCustody(cur)

	state := &sharedCustodyState{}
	startAlicePartialOrder(cur, state)
	cancelBobOrder(cur, state)
	completeAliceOrder(cur, state)
	println("[SCENARIO] done")
}

func setupSharedCustody(cur realm) {
	testing.SetRealm(sharedAdminRealm)
	h.CreatePool(0, cur, sharedFee500)
	h.Fund(0, cur, sharedFooPath, sharedAliceAddr, 5_000_000_000)
	h.Fund(0, cur, sharedBarPath, sharedAliceAddr, 5_000_000_000)
	h.Fund(0, cur, sharedFooPath, sharedBobAddr, 5_000_000_000)
	h.Fund(0, cur, sharedBarPath, sharedBobAddr, 5_000_000_000)
	testing.SetRealm(sharedAliceRealm)
	h.Mint(0, cur, sharedFee500, "1000000")

	testing.SetRealm(sharedAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, sharedKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), sharedExecutionFeeRate)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	h.RegisterName(sharedAdminAddr, "admin")
	h.RegisterName(sharedAliceAddr, "alice")
	h.RegisterName(sharedBobAddr, "bob")
	h.RegisterName(sharedKeeperAddr, "keeper")
	h.PrintConfig()
	h.Eq(uint64(0), router.GetSwapFee())
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(sharedBarPath))
}

func startAlicePartialOrder(cur realm, state *sharedCustodyState) {
	println("[SCENARIO] 1. Alice's partial fill leaves BAR execution fees pending while her FOO principal remains escrowed")

	state.aliceFooBefore = foo.BalanceOf(sharedAliceAddr)
	state.aliceBarBefore = bar.BalanceOf(sharedAliceAddr)
	state.bobFooBefore = foo.BalanceOf(sharedBobAddr)
	state.bobBarBefore = bar.BalanceOf(sharedBobAddr)
	state.keeperFooBefore = foo.BalanceOf(sharedKeeperAddr)
	state.keeperBarBefore = bar.BalanceOf(sharedKeeperAddr)
	state.protocolFeeBarBefore = bar.BalanceOf(sharedProtocolAddr)
	state.protocolFeeAccountingBefore = sharedProtocolFeeAccounting(sharedBarPath)
	state.fooEscrowBefore = foo.BalanceOf(lo.Address())
	state.barEscrowBefore = bar.BalanceOf(lo.Address())

	testing.SetRealm(sharedAliceRealm)
	foo.Approve(cross(cur), lo.Address(), sharedMaxApprove)
	state.aliceOrderID = h.Create(0, cur, sharedFooPath, sharedBarPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(state.aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(state.fooEscrowBefore+1000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(sharedAdminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(sharedKeeperRealm)

	aliceFirstInput, aliceFirstOutput := h.Execute(0, cur, state.aliceOrderID, 400, sharedFooPath+":"+sharedBarPath+":500", "0")
	state.aliceFirstOutput = aliceFirstOutput

	h.Eq(int64(400), aliceFirstInput)

	state.aliceFirstFee = h.FeeFor(state.aliceFirstOutput, sharedExecutionFeeRate)
	h.Ok(state.aliceFirstFee > 0, "Alice partial fill must accrue a positive BAR execution fee")

	alicePartial := lo.GetOrder(state.aliceOrderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, alicePartial.Status(time.Now().Unix()))
	h.Eq(int64(400), alicePartial.FilledInput())
	h.Eq(int64(600), alicePartial.RemainingInput())
	h.Eq(state.aliceFirstOutput, alicePartial.GrossOutput())
	h.Eq(state.aliceFirstFee, alicePartial.ExecutionFee())
	h.Eq(state.aliceBarBefore+state.aliceFirstOutput-state.aliceFirstFee, bar.BalanceOf(sharedAliceAddr))
	h.Eq(state.aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(state.fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+state.aliceFirstFee, bar.BalanceOf(lo.Address()))
	h.Eq(state.aliceFirstFee, lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(state.protocolFeeBarBefore, bar.BalanceOf(sharedProtocolAddr))
	h.Eq(state.protocolFeeAccountingBefore, sharedProtocolFeeAccounting(sharedBarPath))
	sharedAssertNoSpenderAllowances()

	state.alicePartialSnapshot = *alicePartial

	h.Info("Alice's principal and pending BAR fee remain separately accounted")
	h.Detail("protocol fee forwarding halted", true)
	println()
}

func cancelBobOrder(cur realm, state *sharedCustodyState) {
	println("[SCENARIO] 2. Bob's BAR principal is refunded without consuming Alice's pending BAR fee")
	testing.SetRealm(sharedBobRealm)
	bar.Approve(cross(cur), lo.Address(), sharedMaxApprove)
	state.bobOrderID = h.Create(0, cur, sharedBarPath, sharedFooPath, 900, 800, 0, time.Now().Unix()+3600)

	h.Eq(state.bobBarBefore-900, bar.BalanceOf(sharedBobAddr))
	h.Eq(state.bobFooBefore, foo.BalanceOf(sharedBobAddr))
	h.Eq(state.fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+state.aliceFirstFee+900, bar.BalanceOf(lo.Address()))
	h.Eq(state.aliceFirstFee, lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.aliceOrderID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.bobOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, state.aliceOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, state.bobOrderID)))

	bobRefund := h.Cancel(0, cur, state.bobOrderID)
	h.Eq(int64(900), bobRefund)
	h.Eq(state.bobBarBefore, bar.BalanceOf(sharedBobAddr))
	h.Eq(state.bobFooBefore, foo.BalanceOf(sharedBobAddr))
	h.Eq(state.fooEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+state.aliceFirstFee, bar.BalanceOf(lo.Address()))
	h.Eq(state.aliceFirstFee, lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(state.aliceBarBefore+state.aliceFirstOutput-state.aliceFirstFee, bar.BalanceOf(sharedAliceAddr))
	h.Eq(state.aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.aliceOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.bobOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, state.aliceOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, state.bobOrderID)))
	aliceAfterBobCancel := lo.GetOrder(state.aliceOrderID)
	h.Eq(state.alicePartialSnapshot.FilledInput(), aliceAfterBobCancel.FilledInput())
	h.Eq(state.alicePartialSnapshot.RemainingInput(), aliceAfterBobCancel.RemainingInput())
	h.Eq(state.alicePartialSnapshot.GrossOutput(), aliceAfterBobCancel.GrossOutput())
	h.Eq(state.alicePartialSnapshot.ExecutionFee(), aliceAfterBobCancel.ExecutionFee())
	h.Eq(state.protocolFeeBarBefore, bar.BalanceOf(sharedProtocolAddr))
	h.Eq(state.protocolFeeAccountingBefore, sharedProtocolFeeAccounting(sharedBarPath))
	sharedAssertNoSpenderAllowances()
	h.Info("Bob's refund leaves Alice's order active")
	h.PrintOrder(state.aliceOrderID)
	println()
}

func completeAliceOrder(cur realm, state *sharedCustodyState) {
	println("[SCENARIO] 3. Alice completes her order and her pending fee is forwarded exactly once")
	testing.SetRealm(sharedAdminRealm)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	testing.SetRealm(sharedKeeperRealm)

	aliceSecondInput, aliceSecondOutput := h.Execute(0, cur, state.aliceOrderID, 600, sharedFooPath+":"+sharedBarPath+":500", "0")
	h.Eq(int64(600), aliceSecondInput)

	aliceCumulativeGross := state.aliceFirstOutput + aliceSecondOutput
	aliceCumulativeFee := h.FeeFor(aliceCumulativeGross, sharedExecutionFeeRate)
	aliceSecondFee := aliceCumulativeFee - state.aliceFirstFee
	h.Ok(aliceSecondFee > 0, "final fill must add an incremental BAR execution fee")
	h.Eq(state.aliceFooBefore-1000, foo.BalanceOf(sharedAliceAddr))
	h.Eq(state.aliceBarBefore+aliceCumulativeGross-aliceCumulativeFee, bar.BalanceOf(sharedAliceAddr))
	h.Eq(state.bobBarBefore, bar.BalanceOf(sharedBobAddr))
	h.Eq(state.bobFooBefore, foo.BalanceOf(sharedBobAddr))
	h.Eq(state.keeperFooBefore, foo.BalanceOf(sharedKeeperAddr))
	h.Eq(state.keeperBarBefore, bar.BalanceOf(sharedKeeperAddr))
	h.Eq(state.protocolFeeAccountingBefore+aliceCumulativeFee, sharedProtocolFeeAccounting(sharedBarPath))
	h.Eq(state.protocolFeeBarBefore+aliceCumulativeFee, bar.BalanceOf(sharedProtocolAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(sharedBarPath))
	h.Eq(state.fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(state.aliceOrderID) == nil)
	h.Eq(true, lo.GetOrder(state.bobOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.aliceOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.bobOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedAliceAddr, state.aliceOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(sharedBobAddr, state.bobOrderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	sharedAssertNoSpenderAllowances()
	h.Info("Alice forwards the accumulated BAR fee after completion")
	h.Detail("forwarded cumulative BAR fee", sharedProtocolFeeAccounting(sharedBarPath)-state.protocolFeeAccountingBefore)
	println()
}

func sharedProtocolFeeAccounting(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func sharedAssertNoSpenderAllowances() {
	h.Eq(int64(0), foo.Allowance(lo.Address(), sharedRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), sharedRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), sharedProtocolAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), sharedProtocolAddr))
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. Alice's partial fill leaves BAR execution fees pending while her FOO principal remains escrowed
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to alice, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #1 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] Alice's principal and pending BAR fee remain separately accounted
//     protocol fee forwarding halted: true
//
// [SCENARIO] 2. Bob's BAR principal is refunded without consuming Alice's pending BAR fee
// [INFO] CreateOrder by bob
//     input   : BAR -> FOO, deposit 900 BAR, minimum output 800 FOO
//     debited : 900 BAR from bob
//     order   : #2 by bob, BAR -> FOO, OPEN
//     terms   : 900 BAR for 800 FOO, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 BAR, refunded 0 BAR, remaining 900 BAR
//     output  : gross 0 FOO, execution fee 0 FOO, owner net 0 FOO
//     indexes : 2 global, 2 owner entries
//     escrow  : 901 BAR, 600 FOO
//     pending : 1 BAR / 0 FOO execution fees
// [INFO] CancelOrder #2 by bob
//     refund  : 900 BAR
//     settled : previously filled 0 BAR, gross 0 FOO, execution fee 0 FOO
//     order   : #2 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 1 BAR, 600 FOO
//     pending : 1 BAR / 0 FOO execution fees
// [INFO] Bob's refund leaves Alice's order active
//     order   : #1 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 1 global, 1 owner entries
//
// [SCENARIO] 3. Alice completes her order and her pending fee is forwarded exactly once
// [INFO] ExecuteOrderSingle #1 by keeper
//     input   : cap 600 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 600 FOO, pool output 598 BAR, execution fee 3 BAR
//     owner   : paid 595 BAR to alice, input refund 0 FOO
//     total   : filled 1000 FOO, pool output 996 BAR, execution fee 4 BAR, remaining 0 FOO
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Alice forwards the accumulated BAR fee after completion
//     forwarded cumulative BAR fee: 4
//
// [SCENARIO] done
