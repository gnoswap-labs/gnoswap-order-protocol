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
	aliceAddr       = testutils.TestAddress("fill-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("fill-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	routerAddr, _   = access.GetAddress(prbac.ROLE_ROUTER.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

var (
	orderID              uint64
	secondOrderID        uint64
	aliceFooBefore       int64
	aliceBarBefore       int64
	protocolFeeBarBefore int64
	inputEscrowBefore    int64
	outputEscrowBefore   int64
	routeArr             string
	grossOutput          int64
	fee                  int64
	protocolFeeAfterFill int64
)

func main(cur realm) {
	setupFullFill(cur)
	scenarioMinimumOrderPolicy(cur)
	scenarioRejectedAndValidCreates(cur)
	scenarioFullFill(cur)
	scenarioPartialFillAndCancel(cur)
	scenarioNextOrderID(cur)
	println("[SCENARIO] done")
}

func setupFullFill(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "Alice")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(protocolFeeAddr, "ProtocolFee")
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	lo.SetExecutionFeeRate(cross(cur), 15)
	router.SetSwapFee(cross(cur), 0)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
}

func scenarioMinimumOrderPolicy(cur realm) {
	println("[SCENARIO] 1. Admin configures the minimum order size and rejects invalid values")
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	testing.SetRealm(keeperRealm)
	h.Aborts(0, cur, "unauthorized", func() {
		lo.SetMinMakingAmount(cross(cur), 1000)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	testing.SetRealm(adminRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetMinMakingAmount(cross(cur), 0)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetMinMakingAmount(cross(cur), -1)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	lo.SetMinMakingAmount(cross(cur), 1000)
	h.Eq(int64(1000), lo.GetConfig().MinMakingAmount())
	h.PrintConfig()
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println()
}

func scenarioRejectedAndValidCreates(cur realm) {
	println("[SCENARIO] 2. Alice's undersized order is rejected before valid orders are created")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore = bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore = foo.BalanceOf(lo.Address())
	outputEscrowBefore = bar.BalanceOf(lo.Address())
	allowanceBeforeRejectedCreate := foo.Allowance(aliceAddr, lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-004]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 999, 900, 0, time.Now().Unix()+3600)
	})
	h.Eq(aliceFooBefore, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrder(1) == nil)
	h.Info("Undersized create is rejected without debiting or indexing an order")
	h.Detail("Requested input", int64(999))
	h.Detail("Owner input delta", aliceFooBefore-foo.BalanceOf(aliceAddr))
	h.Detail("Order indexes", lo.GetOrders().Size())

	orderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	secondOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(uint64(1), orderID)
	h.Eq(uint64(2), secondOrderID)
	h.Eq(int64(1000), lo.GetOrder(orderID).MakingAmount())
	h.Eq(int64(1000), lo.GetOrder(secondOrderID).MakingAmount())
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 2000)

	println()
}

func scenarioFullFill(cur realm) {
	println("[SCENARIO] 3. The admin raises the minimum; the keeper fully settles the first order")

	testing.SetRealm(adminRealm)
	lo.SetMinMakingAmount(cross(cur), 2000)
	h.Eq(int64(2000), lo.GetConfig().MinMakingAmount())
	h.PrintConfig()
	testing.SetRealm(keeperRealm)

	routeArr = fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	actualInput, output := h.Execute(0, cur, orderID, 1000, routeArr, "100")
	grossOutput = output
	fee = h.FeeFor(grossOutput, feeRate)

	h.Eq(int64(1000), actualInput)
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))

	h.Ok(fee > 0, "the full fill must accrue a nonzero execution fee")
	h.Eq(protocolFeeBarBefore+fee, bar.BalanceOf(protocolFeeAddr))

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 1000)
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))

	protocolFeeAfterFill = bar.BalanceOf(protocolFeeAddr)

	println()
}

func scenarioPartialFillAndCancel(cur realm) {
	println("[SCENARIO] 4. The settled order rejects replay; the second order is partially filled then cancelled")
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 1, routeArr, "100")
	})
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeAfterFill, bar.BalanceOf(protocolFeeAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 1000)
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(secondOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, secondOrderID)))

	partialInput, _ := h.Execute(0, cur, secondOrderID, 400, routeArr, "100")
	h.Eq(int64(400), partialInput)
	h.Eq(int64(400), lo.GetOrder(secondOrderID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(secondOrderID).RemainingInput())
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(int64(2000), lo.GetConfig().MinMakingAmount())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	testing.SetRealm(aliceRealm)
	h.Eq(int64(600), h.Cancel(0, cur, secondOrderID))
	h.Eq(true, lo.GetOrder(secondOrderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(secondOrderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, secondOrderID)))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1400, 0)
	println()
}

func scenarioNextOrderID(cur realm) {
	println("[SCENARIO] 5. A new order receives the next ID after both earlier settlements")

	nextOrderID := h.Create(0, cur, fooPath, barPath, 2000, 1800, 0, time.Now().Unix()+3600)
	h.Eq(uint64(3), nextOrderID)
	h.Eq(int64(2000), lo.GetOrder(nextOrderID).MakingAmount())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	println()
}

// Output:
// [SCENARIO] 1. Admin configures the minimum order size and rejects invalid values
// [EXPECT] reverted with "unauthorized"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-021]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-021]"
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 1000 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 2. Alice's undersized order is rejected before valid orders are created
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-004]"
// [INFO] Undersized create is rejected without debiting or indexing an order
//     Requested input: 999
//     Owner input delta: 0
//     Order indexes: 0
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #2 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. The admin raises the minimum; the keeper fully settles the first order
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 2000 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [INFO] ExecuteOrder #1 by keeper
//     input   : requested 1000 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 1000 FOO, gross 998 BAR, execution fee 1 BAR
//     owner   : paid 997 BAR to Alice, input refund 0 FOO
//     total   : filled 1000 FOO, gross 998 BAR, execution fee 1 BAR, remaining 0 FOO
//     order   : #1 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. The settled order rejects replay; the second order is partially filled then cancelled
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] ExecuteOrder #2 by keeper
//     input   : requested 400 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 400 FOO, gross 398 BAR, execution fee 0 BAR
//     owner   : paid 398 BAR to Alice, input refund 0 FOO
//     total   : filled 400 FOO, gross 398 BAR, execution fee 0 BAR, remaining 600 FOO
//     order   : #2 by Alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 0 BAR, owner net 398 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #2 by Alice
//     refund  : 600 FOO
//     settled : previously filled 400 FOO, gross 398 BAR, execution fee 0 BAR
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 5. A new order receives the next ID after both earlier settlements
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 2000 FOO, minimum output 1800 BAR
//     debited : 2000 FOO from Alice
//     order   : #3 by Alice, FOO -> BAR, OPEN
//     terms   : 2000 FOO for 1800 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 2000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
