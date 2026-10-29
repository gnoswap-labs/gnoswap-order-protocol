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

func main(cur realm) {
	println("[SCENARIO] 1. Admin sets the execution-fee policy and rejects rates outside its bounds")

	testing.SetRealm(adminRealm)
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	h.Eq(int64(300), lo.GetConfig().MinOrderDuration())
	h.Eq(int64(2592000), lo.GetConfig().MaxOrderDuration())
	lo.SetExecutionFeeRate(cross(cur), 0)
	h.Eq(int64(0), lo.GetConfig().ExecutionFeeRate())
	lo.SetExecutionFeeRate(cross(cur), 1000)
	h.Eq(int64(1000), lo.GetConfig().ExecutionFeeRate())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-023]", func() {
		lo.SetExecutionFeeRate(cross(cur), 1001)
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-023]", func() {
		lo.SetExecutionFeeRate(cross(cur), -1)
	})
	h.Eq(int64(1000), lo.GetConfig().ExecutionFeeRate())
	lo.SetExecutionFeeRate(cross(cur), 15)
	h.PrintConfig()
	println("[SCENARIO] 2. Alice creates a FOO-to-BAR order and escrows its full principal")
	foo.Transfer(cross(cur), aliceAddr, 5000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(uint64(1), orderID)
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	createdOrder := lo.GetOrder(orderID)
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
	h.Info("created order", "id", orderID, "inputDebited", aliceFooBefore-foo.BalanceOf(aliceAddr),
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore, "making", createdOrder.MakingAmount(),
		"taking", createdOrder.TakingAmount(), "slippageBps", createdOrder.SlippageBps(),
		"feeRateBps", createdOrder.ExecutionFeeRate(), "status", createdOrder.Status(time.Now().Unix()).String())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	h.Ok(returnedConfig.SetExecutionFeeRate(returnedConfig.ExecutionFeeRate()+1) == nil, "returned config copy accepts a valid execution fee rate")
	h.Eq(configSnapshot, *lo.GetConfig())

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
	h.Info("unauthorized attempts left order unchanged", "id", orderID, "filled", lo.GetOrder(orderID).FilledInput(),
		"remaining", lo.GetOrder(orderID).RemainingInput(), "inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore,
		"ownerInputDebit", aliceFooBefore-foo.BalanceOf(aliceAddr), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()
	h.PrintConfig()
}

// Output:
// [SCENARIO] 1. Admin sets the execution-fee policy and rejects rates outside its bounds
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-023]"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-023]"
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 2. Alice creates a FOO-to-BAR order and escrows its full principal
// [INFO] created order id=1 inputDebited=1000 inputEscrowDelta=1000 making=1000 taking=900 slippageBps=0 feeRateBps=15 status=OPEN
// [INFO] order id=1 owner=g1vdex2ct5v5kkzmrfvdj47h6lta047h6leug2gu pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Bob cannot change the fee policy or withdraw Alice's order principal
// [EXPECT] abort contains="unauthorized: caller"
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-017]"
// [INFO] unauthorized attempts left order unchanged id=1 filled=0 remaining=1000 inputEscrowDelta=1000 ownerInputDebit=1000 globalIndex=1 ownerIndex=1
// [INFO] order id=1 owner=g1vdex2ct5v5kkzmrfvdj47h6lta047h6leug2gu pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
