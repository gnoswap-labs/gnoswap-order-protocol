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
	ownerAddr := setupReadOnlyTree(cur)
	orderID := createReadOnlyQueryTarget(cur, ownerAddr)
	inspectDetachedQueryTrees(ownerAddr, orderID)
	rejectReadOnlyTreeWrites(cur, ownerAddr, orderID)
	verifyReadOnlyTreeState(ownerAddr, orderID)
	println("[SCENARIO] done")
}

func setupReadOnlyTree(cur realm) address {
	adminAddr, _ := access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm := testing.NewUserRealm(adminAddr)
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	ownerAddr := testutils.TestAddress("query-owner")
	fooPath := "gno.land/r/onbloc/foo.FOO"
	barPath := "gno.land/r/onbloc/bar.BAR"

	h.RegisterName(adminAddr, "admin")
	h.RegisterName(ownerAddr, "owner")
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, readOnlyTreeFeeTier, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	h.WhitelistPool(0, cur, barPath, fooPath, readOnlyTreeFeeTier)
	foo.Transfer(cross(cur), ownerAddr, 10000)

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	foo.Approve(cross(cur), lo.Address(), readOnlyTreeApprove)

	return ownerAddr
}

func createReadOnlyQueryTarget(cur realm, ownerAddr address) uint64 {
	println("[SCENARIO] 1. Owner creates an order to inspect detached query snapshots")
	testing.SetRealm(testing.NewUserRealm(ownerAddr))

	fooPath := "gno.land/r/onbloc/foo.FOO"
	barPath := "gno.land/r/onbloc/bar.BAR"

	orderID := h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)
	println()

	return orderID
}

func inspectDetachedQueryTrees(ownerAddr address, orderID uint64) {
	println("[SCENARIO] 2. Global and owner query trees expose detached, read-only order state")
	h.Info("global and owner query snapshots")
	h.PrintConfig()

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	h.Eq(true, orders.Has(plimit.OrderKey(orderID)))
	h.Eq(true, ownerOrders.Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
	h.Detail("global query tree entries", orders.Size())
	h.Detail("owner query tree entries", ownerOrders.Size())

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
	println()
}

func rejectReadOnlyTreeWrites(cur realm, ownerAddr address, orderID uint64) {
	println("[SCENARIO] 3. Mutating the returned global and owner trees is rejected")

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()
	orderKey := plimit.OrderKey(orderID)
	ownerKey := plimit.OwnerOrderKey(ownerAddr, orderID)

	h.Aborts(0, cur, "Set operation not supported on ReadOnlyTree", func() {
		orders.Set(orderKey, lo.GetOrder(orderID))
	})
	h.Aborts(0, cur, "Remove operation not supported on ReadOnlyTree", func() {
		orders.Remove(orderKey)
	})
	h.Eq(1, orders.Size())

	h.Aborts(0, cur, "Set operation not supported on ReadOnlyTree", func() {
		ownerOrders.Set(ownerKey, orderID)
	})
	h.Aborts(0, cur, "Remove operation not supported on ReadOnlyTree", func() {
		ownerOrders.Remove(ownerKey)
	})
	h.Eq(1, ownerOrders.Size())
	h.Eq(true, lo.GetOrder(orderID) != nil)
	h.Eq(false, orders.Has(plimit.OrderKey(999)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(ownerAddr, 999)))
	h.Eq(uint64(orderID), ownerOrders.Get(ownerKey).(uint64))
	println()
}

func verifyReadOnlyTreeState(ownerAddr address, orderID uint64) {
	println("[SCENARIO] 4. Rejected tree writes leave the stored order and both live indexes unchanged")
	h.Eq(true, lo.GetOrder(orderID) != nil)
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, orderID)))
	h.Info("rejected tree writes preserved stored state")
	h.PrintOrder(orderID)
	h.PrintEscrow()
	println()
}

// Output:
// [SCENARIO] 1. Owner creates an order to inspect detached query snapshots
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. Global and owner query trees expose detached, read-only order state
// [INFO] global and owner query snapshots
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
//     global query tree entries: 1
//     owner query tree entries: 1
//
// [SCENARIO] 3. Mutating the returned global and owner trees is rejected
// [EXPECT] reverted with "Set operation not supported on ReadOnlyTree"
// [EXPECT] reverted with "Remove operation not supported on ReadOnlyTree"
// [EXPECT] reverted with "Set operation not supported on ReadOnlyTree"
// [EXPECT] reverted with "Remove operation not supported on ReadOnlyTree"
//
// [SCENARIO] 4. Rejected tree writes leave the stored order and both live indexes unchanged
// [INFO] rejected tree writes preserved stored state
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
