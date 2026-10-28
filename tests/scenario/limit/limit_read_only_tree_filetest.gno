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
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(uint64(1), orderID)

	println("[SCENARIO] Limit query results are detached copies and returned indexes are read-only")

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

	h.Aborts(0, cur, "", func() {
		orders.Set(orderKey, lo.GetOrder(orderID))
	})
	h.Aborts(0, cur, "", func() {
		orders.Remove(orderKey)
	})

	ownerKey := plimit.OwnerOrderKey(ownerAddr, orderID)

	h.Aborts(0, cur, "", func() {
		ownerOrders.Set(ownerKey, orderID)
	})
	h.Aborts(0, cur, "", func() {
		ownerOrders.Remove(ownerKey)
	})
	h.Eq(1, orders.Size())
	h.Eq(1, ownerOrders.Size())
	h.Eq(true, lo.GetOrder(orderID) != nil)
	h.Eq(false, orders.Has(missingOrderKey))
	h.Eq(false, ownerOrders.Has(missingOwnerKey))
	h.Eq(uint64(orderID), ownerOrders.Get(ownerKey).(uint64))
	println("[RESULT] rejected tree writes kept live global/owner indexes", orders.Size(), ownerOrders.Size(), "stored refunded input", lo.GetOrder(orderID).RefundedInput())
}

// Output:
// [SCENARIO] Limit query results are detached copies and returned indexes are read-only
// [RESULT] rejected tree writes kept live global/owner indexes 1 1 stored refunded input 0
