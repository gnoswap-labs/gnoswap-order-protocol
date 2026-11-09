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
	donationFee500           uint32 = 500
	donationExecutionFeeRate int64  = 50
	donationMaxApprove       int64  = 9223372036854775806
	donationFooAmount        int64  = 777
	donationBarAmount        int64  = 888
	donationFooPath                 = "gno.land/r/onbloc/foo.FOO"
	donationBarPath                 = "gno.land/r/onbloc/bar.BAR"
)

var (
	donationAdminAddr, _  = access.GetAddress(prbac.ROLE_ADMIN.String())
	donationAdminRealm    = testing.NewUserRealm(donationAdminAddr)
	donationRouterAddr, _ = access.GetAddress(prbac.ROLE_ROUTER.String())
	donationProtocolAddr  = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	donationAliceAddr     = testutils.TestAddress("donation-alice")
	donationAliceRealm    = testing.NewUserRealm(donationAliceAddr)
	donationKeeperAddr    = testutils.TestAddress("donation-keeper")
	donationKeeperRealm   = testing.NewUserRealm(donationKeeperAddr)
)

type donationScenarioState struct {
	fooEscrowBefore, barEscrowBefore               int64
	aliceFooBefore, aliceBarBefore                 int64
	protocolFeeFooBefore, protocolFeeBarBefore     int64
	fooFeeAccountingBefore, barFeeAccountingBefore int64
	firstOrderID                                   uint64
	firstOutput, firstFee                          int64
}

func main(cur realm) {
	state := &donationScenarioState{}
	setupDonatedTokenScenario(cur, state)
	donateTokens(cur, state)
	partialFillWithDonations(cur, state)
	cancelPartialOrderWithDonations(cur, state)
	finishReverseFillWithDonations(cur, state)
	println("[SCENARIO] done")
}

func setupDonatedTokenScenario(cur realm, state *donationScenarioState) {
	testing.SetRealm(donationAdminRealm)
	h.CreatePool(0, cur, donationFee500)
	h.Fund(0, cur, donationFooPath, donationAliceAddr, 5_000_000_000)
	h.Fund(0, cur, donationBarPath, donationAliceAddr, 5_000_000_000)
	testing.SetRealm(donationAliceRealm)
	h.Mint(0, cur, donationFee500, "1000000")

	testing.SetRealm(donationAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, donationKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetExecutionFeeRate(cross(cur), donationExecutionFeeRate)
	h.RegisterName(donationAdminAddr, "admin")
	h.RegisterName(donationAliceAddr, "alice")
	h.RegisterName(donationKeeperAddr, "keeper")
	h.PrintConfig()
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationFooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationBarPath))

	state.fooEscrowBefore = foo.BalanceOf(lo.Address())
	state.barEscrowBefore = bar.BalanceOf(lo.Address())
	state.aliceFooBefore = foo.BalanceOf(donationAliceAddr)
	state.aliceBarBefore = bar.BalanceOf(donationAliceAddr)
	state.protocolFeeFooBefore = foo.BalanceOf(donationProtocolAddr)
	state.protocolFeeBarBefore = bar.BalanceOf(donationProtocolAddr)
	state.fooFeeAccountingBefore = donationProtocolFeeAccounting(donationFooPath)
	state.barFeeAccountingBefore = donationProtocolFeeAccounting(donationBarPath)
}

func donateTokens(cur realm, state *donationScenarioState) {
	// These transfers are unrelated to any order; trading must preserve them.
	foo.Transfer(cross(cur), lo.Address(), donationFooAmount)
	bar.Transfer(cross(cur), lo.Address(), donationBarAmount)
	h.Eq(state.fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	println("[SCENARIO] 1. Direct FOO/BAR donations enter custody outside order principal")
	h.Info("direct proxy donations")
	h.Detail("FOO donated", foo.BalanceOf(lo.Address())-state.fooEscrowBefore)
	h.Detail("BAR donated", bar.BalanceOf(lo.Address())-state.barEscrowBefore)
	h.PrintEscrow()
	println()
}

func partialFillWithDonations(cur realm, state *donationScenarioState) {
	println("[SCENARIO] 2. A partial fill pays only its measured output fee and leaves donations untouched")
	testing.SetRealm(donationAliceRealm)
	foo.Approve(cross(cur), lo.Address(), donationMaxApprove)
	state.firstOrderID = h.Create(0, cur, donationFooPath, donationBarPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(state.aliceFooBefore-1000, foo.BalanceOf(donationAliceAddr))
	h.Eq(state.fooEscrowBefore+donationFooAmount+1000, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))

	testing.SetRealm(donationKeeperRealm)

	firstInput, firstOutput := h.Execute(0, cur, state.firstOrderID, 400, donationFooPath+":"+donationBarPath+":500", "0")
	state.firstOutput = firstOutput

	h.Eq(int64(400), firstInput)

	state.firstFee = h.FeeFor(state.firstOutput, donationExecutionFeeRate)
	h.Ok(state.firstFee > 0, "partial fill must charge a positive Limit execution fee from actual output")
	h.Eq(state.aliceBarBefore+state.firstOutput-state.firstFee, bar.BalanceOf(donationAliceAddr))
	h.Eq(state.aliceFooBefore-1000, foo.BalanceOf(donationAliceAddr))
	h.Eq(state.fooEscrowBefore+donationFooAmount+600, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationBarPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationFooPath))
	h.Eq(state.barFeeAccountingBefore+state.firstFee, donationProtocolFeeAccounting(donationBarPath))
	h.Eq(state.fooFeeAccountingBefore, donationProtocolFeeAccounting(donationFooPath))
	h.Eq(state.protocolFeeBarBefore+state.firstFee, bar.BalanceOf(donationProtocolAddr))
	h.Eq(state.protocolFeeFooBefore, foo.BalanceOf(donationProtocolAddr))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(state.firstOrderID).Status(time.Now().Unix()))
	h.Eq(int64(600), lo.GetOrder(state.firstOrderID).RemainingInput())
	donationAssertNoSpenderAllowances()
	h.Info("donations preserved after partial fill")
	h.Detail("unrelated FOO remaining in custody", foo.BalanceOf(lo.Address())-state.fooEscrowBefore-600)
	h.Detail("unrelated BAR remaining in custody", bar.BalanceOf(lo.Address())-state.barEscrowBefore)
	println()
}

func cancelPartialOrderWithDonations(cur realm, state *donationScenarioState) {
	println("[SCENARIO] 3. Cancelling the partial order refunds only its remaining FOO")
	testing.SetRealm(donationAliceRealm)

	refund := h.Cancel(0, cur, state.firstOrderID)
	h.Eq(int64(600), refund)
	h.Eq(state.aliceFooBefore-400, foo.BalanceOf(donationAliceAddr))
	h.Eq(state.aliceBarBefore+state.firstOutput-state.firstFee, bar.BalanceOf(donationAliceAddr))
	h.Eq(state.fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	h.Eq(state.barFeeAccountingBefore+state.firstFee, donationProtocolFeeAccounting(donationBarPath))
	h.Eq(true, lo.GetOrder(state.firstOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.firstOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, state.firstOrderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	donationAssertNoSpenderAllowances()
	h.Info("unrelated donations remain after partial cancellation")
	h.Detail("FOO donation preserved", foo.BalanceOf(lo.Address())-state.fooEscrowBefore)
	h.Detail("BAR donation preserved", bar.BalanceOf(lo.Address())-state.barEscrowBefore)
	println()
}

func finishReverseFillWithDonations(cur realm, state *donationScenarioState) {
	println("[SCENARIO] 4. A full reverse fill leaves the unrelated donations in custody")

	aliceFooBeforeFull := foo.BalanceOf(donationAliceAddr)
	aliceBarBeforeFull := bar.BalanceOf(donationAliceAddr)

	testing.SetRealm(donationAliceRealm)
	bar.Approve(cross(cur), lo.Address(), donationMaxApprove)
	fullOrderID := h.Create(0, cur, donationBarPath, donationFooPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(aliceBarBeforeFull-1000, bar.BalanceOf(donationAliceAddr))
	h.Eq(aliceFooBeforeFull, foo.BalanceOf(donationAliceAddr))
	h.Eq(state.fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+donationBarAmount+1000, bar.BalanceOf(lo.Address()))

	testing.SetRealm(donationKeeperRealm)

	fullInput, fullOutput := h.Execute(0, cur, fullOrderID, 1000, donationBarPath+":"+donationFooPath+":500", "0")
	h.Eq(int64(1000), fullInput)

	fullFee := h.FeeFor(fullOutput, donationExecutionFeeRate)
	h.Ok(fullFee > 0, "full fill must charge a positive Limit execution fee from actual output")
	h.Eq(aliceFooBeforeFull+fullOutput-fullFee, foo.BalanceOf(donationAliceAddr))
	h.Eq(aliceBarBeforeFull-1000, bar.BalanceOf(donationAliceAddr))
	h.Eq(state.fooEscrowBefore+donationFooAmount, foo.BalanceOf(lo.Address()))
	h.Eq(state.barEscrowBefore+donationBarAmount, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationFooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(donationBarPath))
	h.Eq(state.fooFeeAccountingBefore+fullFee, donationProtocolFeeAccounting(donationFooPath))
	h.Eq(state.barFeeAccountingBefore+state.firstFee, donationProtocolFeeAccounting(donationBarPath))
	h.Eq(state.protocolFeeFooBefore+fullFee, foo.BalanceOf(donationProtocolAddr))
	h.Eq(state.protocolFeeBarBefore+state.firstFee, bar.BalanceOf(donationProtocolAddr))
	h.Eq(true, lo.GetOrder(fullOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(fullOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, fullOrderID)))
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(state.firstOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(donationAliceAddr, state.firstOrderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	donationAssertNoSpenderAllowances()
	h.Info("donations remain after both settlements")
	h.Detail("FOO donation preserved", foo.BalanceOf(lo.Address())-state.fooEscrowBefore)
	h.Detail("BAR donation preserved", bar.BalanceOf(lo.Address())-state.barEscrowBefore)
	h.Detail("earlier BAR execution fee", state.firstFee)
	println()
}

func donationProtocolFeeAccounting(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

func donationAssertNoSpenderAllowances() {
	h.Eq(int64(0), foo.Allowance(lo.Address(), donationRouterAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), donationRouterAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), donationProtocolAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), donationProtocolAddr))
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. Direct FOO/BAR donations enter custody outside order principal
// [INFO] direct proxy donations
//     FOO donated: 777
//     BAR donated: 888
//     escrow  : 777 FOO, 888 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. A partial fill pays only its measured output fee and leaves donations untouched
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1777 FOO, 888 BAR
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
//     escrow  : 1377 FOO, 888 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] donations preserved after partial fill
//     unrelated FOO remaining in custody: 777
//     unrelated BAR remaining in custody: 888
//
// [SCENARIO] 3. Cancelling the partial order refunds only its remaining FOO
// [INFO] CancelOrder #1 by alice
//     refund  : 600 FOO
//     settled : previously filled 400 FOO, gross 398 BAR, execution fee 1 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 777 FOO, 888 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] unrelated donations remain after partial cancellation
//     FOO donation preserved: 777
//     BAR donation preserved: 888
//
// [SCENARIO] 4. A full reverse fill leaves the unrelated donations in custody
// [INFO] CreateOrder by alice
//     input   : BAR -> FOO, deposit 1000 BAR, minimum output 900 FOO
//     debited : 1000 BAR from alice
//     order   : #2 by alice, BAR -> FOO, OPEN
//     terms   : 1000 BAR for 900 FOO, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 BAR, refunded 0 BAR, remaining 1000 BAR
//     output  : gross 0 FOO, execution fee 0 FOO, owner net 0 FOO
//     indexes : 1 global, 1 owner entries
//     escrow  : 1888 BAR, 777 FOO
//     pending : 0 BAR / 0 FOO execution fees
// [INFO] ExecuteOrderSingle #2 by keeper
//     input   : cap 1000 BAR, route gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500, sqrt price limit 0
//     fill    : sold 1000 BAR, pool output 996 FOO, execution fee 4 FOO
//     owner   : paid 992 FOO to alice, input refund 0 BAR
//     total   : filled 1000 BAR, pool output 996 FOO, execution fee 4 FOO, remaining 0 BAR
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 888 BAR, 777 FOO
//     pending : 0 BAR / 0 FOO execution fees
// [INFO] donations remain after both settlements
//     FOO donation preserved: 777
//     BAR donation preserved: 888
//     earlier BAR execution fee: 1
//
// [SCENARIO] done
