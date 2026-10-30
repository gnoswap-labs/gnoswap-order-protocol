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
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"
)

const maxApprove int64 = 9223372036854775806

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	aliceAddr    = testutils.TestAddress("deadline-alice")
	keeperAddr   = testutils.TestAddress("deadline-keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

type deadlinePolicyState struct {
	baseTime, aliceFooBefore                                     int64
	oldExpiry, newExpiry                                         int64
	oldOrderID, newOrderID                                       uint64
	ownerBalanceAtExpiry, inputEscrowAtExpiry, allowanceAtExpiry int64
	routeArr                                                     string
}

func main(cur realm) {
	registerDeadlinePolicyActors()

	state := &deadlinePolicyState{}
	createInitialDeadlineOrder(cur, state)
	tightenDeadlinePolicy(cur, state)
	checkOldDeadline(cur, state)
	checkNewDeadline(cur, state)
	println("[SCENARIO] done")
}

func registerDeadlinePolicyActors() {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "alice")
	h.RegisterName(keeperAddr, "keeper")
}

func createInitialDeadlineOrder(cur realm, state *deadlinePolicyState) {
	println("[SCENARIO] 1. Initial deadline policy accepts the existing order's expiry")
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetOrderDeadlines(cross(cur), 60, 7776000)
	h.PrintConfig()
	foo.Transfer(cross(cur), aliceAddr, 5000)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	state.aliceFooBefore = foo.BalanceOf(aliceAddr)
	state.baseTime = time.Now().Unix()
	tooShortInitialExpiry := state.baseTime + 59
	tooLongInitialExpiry := state.baseTime + 7776001

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-008]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, tooShortInitialExpiry)
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-009]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, tooLongInitialExpiry)
	})

	state.oldExpiry = state.baseTime + 1200
	state.oldOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, state.oldExpiry)

	h.Eq(state.baseTime, time.Now().Unix())

	oldOrder := lo.GetOrder(state.oldOrderID)
	h.Eq(uint64(1), state.oldOrderID)
	h.Eq(int64(60), lo.GetConfig().MinOrderDuration())
	h.Eq(int64(7776000), lo.GetConfig().MaxOrderDuration())
	h.Eq(state.oldExpiry, oldOrder.ExpiresAt())
	h.Eq(plimit.OrderStatusOpen, oldOrder.Status(state.oldExpiry-1))
	h.Eq(plimit.OrderStatusExpired, oldOrder.Status(state.oldExpiry))
	h.Info("initial deadline policy")
	println()
}

func tightenDeadlinePolicy(cur realm, state *deadlinePolicyState) {
	println("[SCENARIO] 2. Tightened deadlines apply to new orders without rewriting the existing expiry")
	testing.SetRealm(adminRealm)
	lo.SetOrderDeadlines(cross(cur), 1800, 7200)
	h.Eq(int64(1800), lo.GetConfig().MinOrderDuration())
	h.Eq(int64(7200), lo.GetConfig().MaxOrderDuration())
	h.PrintConfig()

	testing.SetRealm(aliceRealm)

	balanceBeforeRejectedCreate := foo.BalanceOf(aliceAddr)
	escrowBeforeRejectedCreate := foo.BalanceOf(lo.Address())
	allowanceBeforeRejectedCreate := foo.Allowance(aliceAddr, lo.Address())
	tooShortExpiry := time.Now().Unix() + 1200

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-008]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, tooShortExpiry)
	})
	h.Eq(balanceBeforeRejectedCreate, foo.BalanceOf(aliceAddr))
	h.Eq(escrowBeforeRejectedCreate, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-007]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, 0)
	})
	h.Eq(balanceBeforeRejectedCreate, foo.BalanceOf(aliceAddr))
	h.Eq(escrowBeforeRejectedCreate, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.oldOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, state.oldOrderID)))
	h.Eq(true, lo.GetOrder(2) == nil)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-007]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, -1)
	})
	h.Eq(balanceBeforeRejectedCreate, foo.BalanceOf(aliceAddr))
	h.Eq(escrowBeforeRejectedCreate, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(state.oldOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, state.oldOrderID)))
	h.Eq(true, lo.GetOrder(2) == nil)

	state.newExpiry = state.baseTime + 2400
	state.newOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, state.newExpiry)
	newOrder := lo.GetOrder(state.newOrderID)
	updatedOldOrder := lo.GetOrder(state.oldOrderID)

	h.Eq(uint64(2), state.newOrderID)
	h.Eq(state.oldExpiry, updatedOldOrder.ExpiresAt())
	h.Eq(state.newExpiry, newOrder.ExpiresAt())
	h.Eq(plimit.OrderStatusOpen, updatedOldOrder.Status(state.oldExpiry-1))
	h.Eq(plimit.OrderStatusExpired, updatedOldOrder.Status(state.oldExpiry))
	h.Eq(plimit.OrderStatusOpen, newOrder.Status(state.newExpiry-1))
	h.Eq(plimit.OrderStatusExpired, newOrder.Status(state.newExpiry))
	h.Eq(state.aliceFooBefore-2000, foo.BalanceOf(aliceAddr))
	h.Eq(int64(2000), foo.BalanceOf(lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	minBoundaryExpiry := state.baseTime + lo.GetConfig().MinOrderDuration()
	minBoundaryID := h.Create(0, cur, fooPath, barPath, 100, 90, 0, minBoundaryExpiry)
	maxBoundaryExpiry := state.baseTime + lo.GetConfig().MaxOrderDuration()
	maxBoundaryID := h.Create(0, cur, fooPath, barPath, 100, 90, 0, maxBoundaryExpiry)

	h.Eq(uint64(3), minBoundaryID)
	h.Eq(uint64(4), maxBoundaryID)
	h.Eq(minBoundaryExpiry, lo.GetOrder(minBoundaryID).ExpiresAt())
	h.Eq(maxBoundaryExpiry, lo.GetOrder(maxBoundaryID).ExpiresAt())
	h.Eq(4, lo.GetOrders().Size())
	h.Eq(4, lo.GetOrdersByOwner().Size())
	h.Eq(state.aliceFooBefore-2200, foo.BalanceOf(aliceAddr))
	h.Eq(int64(2200), foo.BalanceOf(lo.Address()))
	h.Eq(int64(100), h.Cancel(0, cur, minBoundaryID))
	h.Eq(int64(100), h.Cancel(0, cur, maxBoundaryID))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Eq(state.aliceFooBefore-2000, foo.BalanceOf(aliceAddr))
	h.Eq(int64(2000), foo.BalanceOf(lo.Address()))
	h.Info("updated deadline policy")
	h.Detail("existing order retained", state.oldOrderID)
	h.Detail("owner input debit", state.aliceFooBefore-foo.BalanceOf(aliceAddr))

	state.ownerBalanceAtExpiry = foo.BalanceOf(aliceAddr)
	state.inputEscrowAtExpiry = foo.BalanceOf(lo.Address())
	state.allowanceAtExpiry = foo.Allowance(aliceAddr, lo.Address())
	state.routeArr = fooPath + ":" + barPath + ":500"

	println()
}

func checkOldDeadline(cur realm, state *deadlinePolicyState) {
	println("[SCENARIO] 3. At the old deadline the old order expires while the later order remains open")
	testing.SkipHeights(240)
	h.Eq(state.oldExpiry, time.Now().Unix())
	testing.SetRealm(keeperRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), state.oldOrderID, 1, state.routeArr, "100")
	})

	oldAtExpiry := lo.GetOrder(state.oldOrderID)
	newAtOldExpiry := lo.GetOrder(state.newOrderID)

	h.Eq(plimit.OrderStatusExpired, oldAtExpiry.Status(state.oldExpiry))
	h.Eq(plimit.OrderStatusOpen, newAtOldExpiry.Status(state.oldExpiry))
	h.Eq(int64(0), oldAtExpiry.FilledInput())
	h.Eq(int64(0), newAtOldExpiry.FilledInput())
	h.Eq(int64(1000), oldAtExpiry.RemainingInput())
	h.Eq(int64(1000), newAtOldExpiry.RemainingInput())
	h.Eq(state.ownerBalanceAtExpiry, foo.BalanceOf(aliceAddr))
	h.Eq(state.inputEscrowAtExpiry, foo.BalanceOf(lo.Address()))
	h.Eq(state.allowanceAtExpiry, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Info("at old order deadline")
	h.Detail("old order status", oldAtExpiry.Status(state.oldExpiry).String())
	h.Detail("new order status", newAtOldExpiry.Status(state.oldExpiry).String())
	h.Detail("owner input change", foo.BalanceOf(aliceAddr)-state.ownerBalanceAtExpiry)
	h.PrintOrder(state.oldOrderID)
	h.PrintOrder(state.newOrderID)
	h.PrintEscrow()
	println()
}

func checkNewDeadline(cur realm, state *deadlinePolicyState) {
	println("[SCENARIO] 4. At the later deadline both orders are expired and remain indexed until settlement")
	testing.SkipHeights(240)
	h.Eq(state.newExpiry, time.Now().Unix())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), state.newOrderID, 1, state.routeArr, "100")
	})

	oldAtExpiry := lo.GetOrder(state.oldOrderID)
	newAtExpiry := lo.GetOrder(state.newOrderID)

	h.Eq(plimit.OrderStatusExpired, oldAtExpiry.Status(state.newExpiry))
	h.Eq(plimit.OrderStatusExpired, newAtExpiry.Status(state.newExpiry))
	h.Eq(int64(0), oldAtExpiry.FilledInput())
	h.Eq(int64(0), newAtExpiry.FilledInput())
	h.Eq(int64(1000), oldAtExpiry.RemainingInput())
	h.Eq(int64(1000), newAtExpiry.RemainingInput())
	h.Eq(state.ownerBalanceAtExpiry, foo.BalanceOf(aliceAddr))
	h.Eq(state.inputEscrowAtExpiry, foo.BalanceOf(lo.Address()))
	h.Eq(state.allowanceAtExpiry, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(2, lo.GetOrdersByOwner().Size())
	h.Info("at new order deadline")
	h.Detail("old order status", oldAtExpiry.Status(state.newExpiry).String())
	h.Detail("new order status", newAtExpiry.Status(state.newExpiry).String())
	h.Detail("owner input change", foo.BalanceOf(aliceAddr)-state.ownerBalanceAtExpiry)
	h.PrintOrder(state.oldOrderID)
	h.PrintOrder(state.newOrderID)
	h.PrintEscrow()
	println()
}

// Output:
// [SCENARIO] 1. Initial deadline policy accepts the existing order's expiry
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 60-7776000s
//     cleanup : at most 100 orders examined per page
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-008]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-009]"
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234569090
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] initial deadline policy
//
// [SCENARIO] 2. Tightened deadlines apply to new orders without rewriting the existing expiry
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 1800-7200s
//     cleanup : at most 100 orders examined per page
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-008]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-007]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-007]"
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #2 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234570290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from alice
//     order   : #3 by alice, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234569690
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 2100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from alice
//     order   : #4 by alice, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234575090
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 4 global, 4 owner entries
//     escrow  : 2200 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #3 by alice
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #3 removed
//     indexes : 3 global, 3 owner entries
//     escrow  : 2100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #4 by alice
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #4 removed
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] updated deadline policy
//     existing order retained: 1
//     owner input debit: 2000
//
// [SCENARIO] 3. At the old deadline the old order expires while the later order remains open
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-012]"
// [INFO] at old order deadline
//     old order status: EXPIRED
//     new order status: OPEN
//     owner input change: 0
//     order   : #1 by alice, FOO -> BAR, EXPIRED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234569090
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     order   : #2 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234570290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. At the later deadline both orders are expired and remain indexed until settlement
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-012]"
// [INFO] at new order deadline
//     old order status: EXPIRED
//     new order status: EXPIRED
//     owner input change: 0
//     order   : #1 by alice, FOO -> BAR, EXPIRED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234569090
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     order   : #2 by alice, FOO -> BAR, EXPIRED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234570290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
