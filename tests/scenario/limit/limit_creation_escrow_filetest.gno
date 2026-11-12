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
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"
)

const maxApprove int64 = 9223372036854775806

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	aliceAddr    = testutils.TestAddress("create-alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("create-bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)
var (
	orderID           uint64
	aliceFooBefore    int64
	inputEscrowBefore int64
)

func main(cur realm) {
	setupScenario(cur)
	scenarioExecutionFeePolicy(cur)
	scenarioCreateOrder(cur)
	scenarioUnauthorizedAttempts(cur)
	println("[SCENARIO] done")
}

func setupScenario(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "Alice")
	h.RegisterName(bobAddr, "Bob")
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, 500)
}

func scenarioExecutionFeePolicy(cur realm) {
	println("[SCENARIO] 1. Admin sets the execution-fee policy and rejects rates outside its bounds")

	testing.SetRealm(adminRealm)
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	h.Eq(int64(300), lo.GetConfig().MinOrderDuration())
	lo.SetExecutionFeeRate(cross(cur), 0)
	h.Eq(int64(0), lo.GetConfig().ExecutionFeeRate())
	lo.SetExecutionFeeRate(cross(cur), 1000)
	h.Eq(int64(1000), lo.GetConfig().ExecutionFeeRate())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-020]", func() {
		lo.SetExecutionFeeRate(cross(cur), 1001)
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-020]", func() {
		lo.SetExecutionFeeRate(cross(cur), -1)
	})
	h.Eq(int64(1000), lo.GetConfig().ExecutionFeeRate())
	lo.SetExecutionFeeRate(cross(cur), 15)
	h.PrintConfig()
	println()
}

func scenarioCreateOrder(cur realm) {
	println("[SCENARIO] 2. Alice creates a FOO-to-BAR order and escrows its full principal")
	foo.Transfer(cross(cur), aliceAddr, 5000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	inputEscrowBefore = foo.BalanceOf(lo.Address())
	orderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+2_678_400)

	h.Eq(uint64(1), orderID)
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	createdOrder := lo.GetOrder(orderID)
	h.Eq(int64(2_678_400), createdOrder.ExpiresAt()-createdOrder.CreatedAt())
	h.Eq(int64(1000), createdOrder.MakingAmount())
	h.Eq(int64(900), createdOrder.TakingAmount())
	h.Eq(int64(0), createdOrder.SlippageBps())
	h.Eq(fooPath, createdOrder.TokenIn())
	h.Eq(barPath, createdOrder.TokenOut())
	h.Eq(int64(15), createdOrder.ExecutionFeeRate())
	h.Eq(plimit.OrderStatusOpen, createdOrder.Status(time.Now().Unix()))
	h.Eq(true, createdOrder.IsActive(time.Now().Unix()))
	detachedOrder := *createdOrder
	h.Eq(int64(1000), detachedOrder.RefundInput())
	h.Eq(int64(1000), detachedOrder.RefundedInput())
	h.Eq(int64(0), createdOrder.RefundedInput())
	h.Eq(int64(0), lo.GetOrder(orderID).RefundedInput())

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	h.Ok(returnedConfig.SetExecutionFeeRate(returnedConfig.ExecutionFeeRate()+1) == nil, "returned config copy accepts a valid execution fee rate")
	h.Eq(configSnapshot, *lo.GetConfig())
	println()
}

func scenarioUnauthorizedAttempts(cur realm) {
	println("[SCENARIO] 3. Bob cannot change the fee policy or withdraw Alice's order principal")
	testing.SetRealm(bobRealm)
	h.Aborts(0, cur, "unauthorized: caller", func() {
		lo.SetExecutionFeeRate(cross(cur), 25)
	})
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-017]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	h.Eq(int64(0), lo.GetOrder(orderID).FilledInput())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Info("Unauthorized attempts leave the order and custody unchanged")
	h.Detail("Owner input debit", aliceFooBefore-foo.BalanceOf(aliceAddr))
	h.Detail("Order indexes", lo.GetOrders().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
	h.PrintConfig()
	println()
}

// Output:
// [SCENARIO] 1. Admin sets the execution-fee policy and rejects rates outside its bounds
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-020]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-020]"
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 2. Alice creates a FOO-to-BAR order and escrows its full principal
// [INFO] CreateOrder by Alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from Alice
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1237246290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Bob cannot change the fee policy or withdraw Alice's order principal
// [EXPECT] reverted with "unauthorized: caller"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-017]"
// [INFO] Unauthorized attempts leave the order and custody unchanged
//     Owner input debit: 1000
//     Order indexes: 1
//     order   : #1 by Alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1237246290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] done
