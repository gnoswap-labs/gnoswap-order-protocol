// PKGPATH: gno.land/r/demo/main

package main

import (
	"chain"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	implv1 "gno.land/r/gnoswap/order/limit/impl/v1"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/router"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	cancelFooPath        = "gno.land/r/onbloc/foo.FOO"
	cancelBarPath        = "gno.land/r/onbloc/bar.BAR"
	cancelV0Path         = "gno.land/r/gnoswap/order/limit/impl/v0"
	cancelV1Path         = "gno.land/r/gnoswap/order/limit/impl/v1"
	cancelApproval int64 = 100_000
)

var (
	cancelAdmin    = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	cancelOwner    = testutils.TestAddress("cross-version-owner")
	cancelKeeper   = testutils.TestAddress("cross-version-keeper")
	cancelRouter   = chain.PackageAddress("gno.land/r/gnoswap/router")
	cancelProtocol = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
)

type cancellationLedger struct {
	ownerFoo, ownerBar, escrowFoo, escrowBar, protocolBar int64
	pendingFoo, pendingBar, ownerAllowance                int64
	routerFooAllowance, routerBarAllowance                int64
	protocolFooAllowance, protocolBarAllowance            int64
}

type crossVersionCancellationState struct {
	openID, partialID       uint64
	openOrder, partialOrder plimit.Order
	config                  plimit.Config
	beforeSwitch            cancellationLedger
}

func main(cur realm) {
	state := setupCrossVersionCancellation(cur)
	prepareV0CancellationOrders(cur, state)
	activateV1ForCancellation(cur, state)
	cancelV0OrdersOnV1(cur, state)
	prepareV1CancellationOrders(cur, state)
	rollbackForCancellation(cur, state)
	cancelV1OrdersOnV0(cur, state)
	println("[SCENARIO] done")
}

func setupCrossVersionCancellation(cur realm) *crossVersionCancellationState {
	h.RegisterName(cancelAdmin, "admin")
	h.RegisterName(cancelOwner, "owner")
	h.RegisterName(cancelKeeper, "keeper")
	h.RegisterName(cancelProtocol, "ProtocolFee")
	testing.SetRealm(testing.NewUserRealm(cancelAdmin))
	h.CreatePool(0, cur, 500)
	h.Mint(0, cur, 500, "10000000")
	h.Fund(0, cur, cancelFooPath, cancelOwner, cancelApproval)
	lo.SetExecutionFeeRate(cross(cur), 50)
	router.SetSwapFee(cross(cur), 0)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, cancelKeeper)
	testing.SetRealm(testing.NewUserRealm(cancelOwner))
	foo.Approve(cross(cur), lo.Address(), cancelApproval)
	h.Eq(cancelV0Path, lo.GetImplementationPackagePath())
	h.Eq(0, implv1.InitializeCount())
	h.PrintConfig()

	return &crossVersionCancellationState{}
}

func prepareV0CancellationOrders(cur realm, state *crossVersionCancellationState) {
	println("[SCENARIO] 1. V0 creates an open order and partially fills a second order")
	prepareCancellationOrders(cur, state)
	h.Eq(uint64(1), state.openID)
	h.Eq(uint64(2), state.partialID)
	println()
}

func activateV1ForCancellation(cur realm, state *crossVersionCancellationState) {
	println("[SCENARIO] 2. Independent V1 activates without replacing either V0-owned order")
	switchCancellationImplementation(cur, state, cancelV1Path)
	println()
}

func cancelV0OrdersOnV1(cur realm, state *crossVersionCancellationState) {
	println("[SCENARIO] 3. V1 updates V0-owned config and cancels both orders for exactly 1000 plus 600 FOO")
	testing.SetRealm(testing.NewUserRealm(cancelAdmin))
	lo.SetMinMakingAmount(cross(cur), 200)
	h.Eq(int64(200), lo.GetConfig().MinMakingAmount())
	state.config = *lo.GetConfig()

	h.Info("V1 updated the V0-owned configuration through its receiver method")
	cancelForeignOrders(cur, state)
	println()
}

func prepareV1CancellationOrders(cur realm, state *crossVersionCancellationState) {
	println("[SCENARIO] 4. V1 creates another open order and partially fills a second order")
	prepareCancellationOrders(cur, state)
	h.Eq(uint64(3), state.openID)
	h.Eq(uint64(4), state.partialID)
	println()
}

func rollbackForCancellation(cur realm, state *crossVersionCancellationState) {
	println("[SCENARIO] 5. V0 reactivates without replacing either V1-owned order")
	switchCancellationImplementation(cur, state, cancelV0Path)
	println()
}

func cancelV1OrdersOnV0(cur realm, state *crossVersionCancellationState) {
	println("[SCENARIO] 6. V0 cancels both V1-owned orders with no readonly-taint write or double refund")
	cancelForeignOrders(cur, state)
	println()
}

func prepareCancellationOrders(cur realm, state *crossVersionCancellationState) {
	testing.SetRealm(testing.NewUserRealm(cancelOwner))

	state.openID = h.Create(0, cur, cancelFooPath, cancelBarPath, 1000, 900, 0, time.Now().Unix()+3600)
	state.partialID = h.Create(0, cur, cancelFooPath, cancelBarPath, 1000, 900, 0, time.Now().Unix()+3600)

	testing.SetRealm(testing.NewUserRealm(cancelKeeper))
	h.Execute(0, cur, state.partialID, 400, cancelFooPath+":"+cancelBarPath+":500", "0")
	state.openOrder = *lo.GetOrder(state.openID)
	state.partialOrder = *lo.GetOrder(state.partialID)
	h.Eq(int64(0), state.openOrder.FilledInput())
	h.Eq(int64(400), state.partialOrder.FilledInput())
	h.Eq(int64(600), state.partialOrder.RemainingInput())
	state.config = *lo.GetConfig()
	state.beforeSwitch = cancellationBalances()
	h.Eq(int64(1600), state.beforeSwitch.escrowFoo)
	h.Eq(int64(0), state.beforeSwitch.escrowBar)
	h.Eq(int64(0), state.beforeSwitch.pendingFoo)
	h.Eq(int64(0), state.beforeSwitch.pendingBar)
}

func switchCancellationImplementation(cur realm, state *crossVersionCancellationState, target string) {
	testing.SetRealm(testing.NewUserRealm(cancelAdmin))
	lo.UpgradeImpl(cross(cur), target)
	h.Eq(target, lo.GetImplementationPackagePath())
	h.Eq(1, implv1.InitializeCount())
	h.Eq(state.config, *lo.GetConfig())
	h.Eq(state.beforeSwitch, cancellationBalances())
	h.Eq(state.openOrder, *lo.GetOrder(state.openID))
	h.Eq(int64(0), state.beforeSwitch.routerFooAllowance)
	h.Eq(int64(0), state.beforeSwitch.routerBarAllowance)
	h.Eq(int64(0), state.beforeSwitch.protocolFooAllowance)
	h.Eq(int64(0), state.beforeSwitch.protocolBarAllowance)
	h.Eq(state.partialOrder, *lo.GetOrder(state.partialID))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Detail("implementation", target)
	h.Detail("v1 initializer runs", implv1.InitializeCount())
}

func cancelForeignOrders(cur realm, state *crossVersionCancellationState) {
	testing.SetRealm(testing.NewUserRealm(cancelOwner))
	h.Eq(int64(1000), h.Cancel(0, cur, state.openID))
	expected := state.beforeSwitch
	expected.ownerFoo += 1000
	expected.escrowFoo -= 1000
	h.Eq(expected, cancellationBalances())
	h.Eq(state.partialOrder, *lo.GetOrder(state.partialID))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(int64(600), h.Cancel(0, cur, state.partialID))

	expected.ownerFoo += 600
	expected.escrowFoo -= 600
	h.Eq(expected, cancellationBalances())
	h.Eq(state.config, *lo.GetConfig())
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.CancelOrder(cross(cur), state.partialID)
	})
	h.Eq(expected, cancellationBalances())
	h.Info("foreign-order cancellation preserved prior output and fees; input custody is fully reconciled")
	h.PrintEscrow()
}

func cancellationBalances() cancellationLedger {
	return cancellationLedger{
		ownerFoo: foo.BalanceOf(cancelOwner), ownerBar: bar.BalanceOf(cancelOwner),
		escrowFoo: foo.BalanceOf(lo.Address()), escrowBar: bar.BalanceOf(lo.Address()),
		protocolBar: bar.BalanceOf(cancelProtocol),
		pendingFoo:  lo.GetPendingExecutionFeeAmount(cancelFooPath), pendingBar: lo.GetPendingExecutionFeeAmount(cancelBarPath),
		ownerAllowance:     foo.Allowance(cancelOwner, lo.Address()),
		routerFooAllowance: foo.Allowance(lo.Address(), cancelRouter), routerBarAllowance: bar.Allowance(lo.Address(), cancelRouter),
		protocolFooAllowance: foo.Allowance(lo.Address(), cancelProtocol), protocolBarAllowance: bar.Allowance(lo.Address(), cancelProtocol),
	}
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. V0 creates an open order and partially fills a second order
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #2 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #2 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. Independent V1 activates without replacing either V0-owned order
//     implementation: gno.land/r/gnoswap/order/limit/impl/v1
//     v1 initializer runs: 1
//
// [SCENARIO] 3. V1 updates V0-owned config and cancels both orders for exactly 1000 plus 600 FOO
// [INFO] V1 updated the V0-owned configuration through its receiver method
// [INFO] CancelOrder #1 by owner
//     refund  : 1000 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #1 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #2 by owner
//     refund  : 600 FOO
//     settled : previously filled 400 FOO, gross 398 BAR, execution fee 1 BAR
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] foreign-order cancellation preserved prior output and fees; input custody is fully reconciled
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. V1 creates another open order and partially fills a second order
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #3 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #4 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle #4 by keeper
//     input   : cap 400 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 400 FOO, pool output 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 398 BAR, execution fee 1 BAR, remaining 600 FOO
//     order   : #4 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 5. V0 reactivates without replacing either V1-owned order
//     implementation: gno.land/r/gnoswap/order/limit/impl/v0
//     v1 initializer runs: 1
//
// [SCENARIO] 6. V0 cancels both V1-owned orders with no readonly-taint write or double refund
// [INFO] CancelOrder #3 by owner
//     refund  : 1000 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #3 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #4 by owner
//     refund  : 600 FOO
//     settled : previously filled 400 FOO, gross 398 BAR, execution fee 1 BAR
//     order   : #4 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-010]"
// [INFO] foreign-order cancellation preserved prior output and fees; input custody is fully reconciled
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
