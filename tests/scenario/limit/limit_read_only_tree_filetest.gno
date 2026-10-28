// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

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

var readOnlyTreeTest = &testing.T{}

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
	eq(uint64(1), orderID)

	println("[SCENARIO] Limit query results are detached copies and returned indexes are read-only")

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	eq(1, orders.Size())
	eq(1, ownerOrders.Size())
	eq(true, orders.Has(plimit.OrderKey(orderID)))
	eq(true, ownerOrders.Has(plimit.OwnerOrderKey(ownerAddr, orderID)))

	missingOrderKey := plimit.OrderKey(999)
	missingOwnerKey := plimit.OwnerOrderKey(ownerAddr, 999)

	eq(true, lo.GetOrder(999) == nil)
	eq(false, orders.Has(missingOrderKey))
	eq(nil, orders.Get(missingOrderKey))
	eq(false, ownerOrders.Has(missingOwnerKey))
	eq(nil, ownerOrders.Get(missingOwnerKey))

	orderKey := plimit.OrderKey(orderID)
	treeOrder := orders.Get(orderKey).(*plimit.Order)
	treeOrderSnapshot := *treeOrder
	eq(int64(1000), treeOrder.RefundInput())
	eq(int64(1000), treeOrder.RefundedInput())
	eq(int64(0), treeOrderSnapshot.RefundedInput())
	eq(int64(0), lo.GetOrder(orderID).RefundedInput())
	eq(int64(0), orders.Get(orderKey).(*plimit.Order).RefundedInput())

	readOnlyTreeAborts(cur, "", func() {
		orders.Set(orderKey, lo.GetOrder(orderID))
	})
	readOnlyTreeAborts(cur, "", func() {
		orders.Remove(orderKey)
	})

	ownerKey := plimit.OwnerOrderKey(ownerAddr, orderID)

	readOnlyTreeAborts(cur, "", func() {
		ownerOrders.Set(ownerKey, orderID)
	})
	readOnlyTreeAborts(cur, "", func() {
		ownerOrders.Remove(ownerKey)
	})
	eq(1, orders.Size())
	eq(1, ownerOrders.Size())
	eq(true, lo.GetOrder(orderID) != nil)
	eq(false, orders.Has(missingOrderKey))
	eq(false, ownerOrders.Has(missingOwnerKey))
	eq(uint64(orderID), ownerOrders.Get(ownerKey).(uint64))
	println("[RESULT] rejected tree writes kept live global/owner indexes", orders.Size(), ownerOrders.Size(), "stored refunded input", lo.GetOrder(orderID).RefundedInput())
}

func readOnlyTreeAborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(readOnlyTreeTest, cur, code, fn) {
		panic("expected abort " + code)
	}
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Limit query results are detached copies and returned indexes are read-only
// [RESULT] rejected tree writes kept live global/owner indexes 1 1 stored refunded input 0
