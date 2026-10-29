// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/onbloc/foo"
)

const (
	readOnlyTreeFeeTier uint32 = 500
	readOnlyTreeApprove int64  = 9223372036854775806
)

func main(cur realm) {
	adminAddr, _ := access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm := testing.NewUserRealm(adminAddr)
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	ownerAddr := testutils.TestAddress("query-owner")
	ownerRealm := testing.NewUserRealm(ownerAddr)
	fooPath := "gno.land/r/onbloc/foo.FOO"
	barPath := "gno.land/r/onbloc/bar.BAR"

	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, readOnlyTreeFeeTier, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), ownerAddr, 10000)

	testing.SetRealm(ownerRealm)
	foo.Approve(cross(cur), lo.Address(), readOnlyTreeApprove)
	println("[SCENARIO] 1. Owner creates an order to inspect detached query snapshots")

	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)

	println("[SCENARIO] 2. Global and owner query trees expose detached, read-only order state")
	h.Info("created read-only query target", "id", orderID, "making", lo.GetOrder(orderID).MakingAmount(),
		"inputEscrow", foo.BalanceOf(lo.Address()), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size())
	h.PrintConfig()
	h.PrintOrder(orderID)
	h.PrintEscrow()

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	h.Eq(true, orders.Has(plimit.OrderKey(orderID)))
	h.Eq(true, ownerOrders.Has(plimit.OwnerOrderKey(ownerAddr, orderID)))

	missingOrderKey := plimit.OrderKey(999)
	missingOwnerKey := plimit.OwnerOrderKey(ownerAddr, 999)

	h.Eq(true, lo.GetOrder(999) == nil)
	h.Eq(false, orders.Has(missingOrderKey))
	h.Eq(nil, orders.Get(missingOrderKey))
	h.Eq(false, ownerOrders.Has(missingOwnerKey))
	h.Eq(nil, ownerOrders.Get(missingOwnerKey))

	orderKey := plimit.OrderKey(orderID)
	treeOrder := orders.Get(orderKey).(*plimit.Order)
	treeOrderSnapshot := *treeOrder
	h.Eq(int64(1000), treeOrder.RefundInput())
	h.Eq(int64(1000), treeOrder.RefundedInput())
	h.Eq(int64(0), treeOrderSnapshot.RefundedInput())
	h.Eq(int64(0), lo.GetOrder(orderID).RefundedInput())
	h.Eq(int64(0), orders.Get(orderKey).(*plimit.Order).RefundedInput())

	println("[SCENARIO] 3. Mutating the returned global and owner trees is rejected")
	h.Aborts(0, cur, "Set operation not supported on ReadOnlyTree", func() {
		orders.Set(orderKey, lo.GetOrder(orderID))
	})
	h.Aborts(0, cur, "Remove operation not supported on ReadOnlyTree", func() {
		orders.Remove(orderKey)
	})
	h.Eq(1, orders.Size())

	ownerKey := plimit.OwnerOrderKey(ownerAddr, orderID)

	h.Aborts(0, cur, "Set operation not supported on ReadOnlyTree", func() {
		ownerOrders.Set(ownerKey, orderID)
	})
	h.Aborts(0, cur, "Remove operation not supported on ReadOnlyTree", func() {
		ownerOrders.Remove(ownerKey)
	})
	h.Eq(1, ownerOrders.Size())
	h.Eq(true, lo.GetOrder(orderID) != nil)
	h.Eq(false, orders.Has(missingOrderKey))
	h.Eq(false, ownerOrders.Has(missingOwnerKey))
	h.Eq(uint64(orderID), ownerOrders.Get(ownerKey).(uint64))
	println("[SCENARIO] 4. Rejected tree writes leave the stored order and both live indexes unchanged")
	h.Info("rejected tree writes preserved stored state", "id", orderID,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size(),
		"storedRefundedInput", lo.GetOrder(orderID).RefundedInput(),
		"snapshotRefundedInput", treeOrderSnapshot.RefundedInput())
	h.PrintOrder(orderID)
	h.PrintEscrow()
}

// Output:
// [SCENARIO] 1. Owner creates an order to inspect detached query snapshots
// [SCENARIO] 2. Global and owner query trees expose detached, read-only order state
// [INFO] created read-only query target id=1 making=1000 inputEscrow=1000 globalIndex=1 ownerIndex=1
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [INFO] order id=1 owner=g1w96k2une94hhwmn9wf047h6lta047h6lsczc7r pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Mutating the returned global and owner trees is rejected
// [EXPECT] abort contains="Set operation not supported on ReadOnlyTree"
// [EXPECT] abort contains="Remove operation not supported on ReadOnlyTree"
// [EXPECT] abort contains="Set operation not supported on ReadOnlyTree"
// [EXPECT] abort contains="Remove operation not supported on ReadOnlyTree"
// [SCENARIO] 4. Rejected tree writes leave the stored order and both live indexes unchanged
// [INFO] rejected tree writes preserved stored state id=1 globalIndex=1 ownerIndex=1 storedRefundedInput=0 snapshotRefundedInput=0
// [INFO] order id=1 owner=g1w96k2une94hhwmn9wf047h6lta047h6lsczc7r pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=1000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
