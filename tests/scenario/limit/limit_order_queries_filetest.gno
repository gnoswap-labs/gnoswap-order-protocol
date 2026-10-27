// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	aliceAddr    = testutils.TestAddress("query-alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("query-bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

var t = &testing.T{}

func main(cur realm) {
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), aliceAddr, 10000)
	foo.Transfer(cross(cur), bobAddr, 10000)
	expiry := time.Now().Unix() + 3600

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	id1 := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bobFooBefore := foo.BalanceOf(bobAddr)
	id2 := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(aliceRealm)
	id3 := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(bobRealm)
	id4 := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(aliceRealm)
	id5 := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(bobRealm)
	id6 := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(aliceRealm)
	id7 := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, expiry)
	eq(uint64(1), id1)
	eq(uint64(2), id2)
	eq(uint64(3), id3)
	eq(uint64(4), id4)
	eq(uint64(5), id5)
	eq(uint64(6), id6)
	eq(uint64(7), id7)

	eq(int64(1000), lo.CancelOrder(cross(cur), id3))
	testing.SetRealm(bobRealm)
	eq(int64(1000), lo.CancelOrder(cross(cur), id4))
	eq(aliceFooBefore-3000, foo.BalanceOf(aliceAddr))
	eq(bobFooBefore-2000, foo.BalanceOf(bobAddr))

	// Global pages traverse the actual order-key range and preserve the exclusive cursor.
	assertIDs([]uint64{1, 2, 3}, globalOrderPage(0, 3))
	assertIDs([]uint64{4, 5, 6}, globalOrderPage(3, 3))
	assertIDs([]uint64{7}, globalOrderPage(6, 3))
	assertIDs([]uint64{}, globalOrderPage(7, 3))

	// Owner pages traverse each owner's prefixed key range and preserve history.
	assertIDs([]uint64{1, 3}, ownerOrderPage(aliceAddr, 0, 2))
	assertIDs([]uint64{5, 7}, ownerOrderPage(aliceAddr, 3, 2))
	assertIDs([]uint64{}, ownerOrderPage(aliceAddr, 7, 2))
	assertIDs([]uint64{2}, ownerOrderPage(bobAddr, 0, 1))
	assertIDs([]uint64{4, 6}, ownerOrderPage(bobAddr, 2, 2))
	assertIDs([]uint64{}, ownerOrderPage(bobAddr, 6, 2))
	assertIDs([]uint64{}, ownerOrderPage(testutils.TestAddress("query-empty"), 0, 10))

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()
	eq(7, orders.Size())
	eq(7, ownerOrders.Size())
	eq(uint64(3), ownerOrders.Get(plimit.OwnerOrderKey(aliceAddr, id3)).(uint64))
	eq(uint64(4), ownerOrders.Get(plimit.OwnerOrderKey(bobAddr, id4)).(uint64))

	// Terminal orders remain queryable in both indexes with their final accounting.
	id3Order := lo.GetOrder(id3)
	eq(plimit.OrderStatusCancelled, id3Order.Status())
	eq(int64(1000), id3Order.RefundedInput())
	eq(int64(0), id3Order.RemainingInput())
	eq(aliceAddr, id3Order.Owner())
	id4Order := lo.GetOrder(id4)
	eq(plimit.OrderStatusCancelled, id4Order.Status())
	eq(int64(1000), id4Order.RefundedInput())
	eq(bobAddr, id4Order.Owner())
	eq(plimit.OrderStatusActive, lo.GetOrder(id5).Status())

	// Missing objects and index entries return nil and do not appear in either tree.
	missingOrderKey := plimit.OrderKey(999)
	missingOwnerKey := plimit.OwnerOrderKey(aliceAddr, 999)
	eq(true, lo.GetOrder(999) == nil)
	eq(false, orders.Has(missingOrderKey))
	eq(nil, orders.Get(missingOrderKey))
	eq(false, ownerOrders.Has(missingOwnerKey))
	eq(nil, ownerOrders.Get(missingOwnerKey))

	// Tree reads are detached as well as direct order reads.
	orderKey := plimit.OrderKey(id3)
	treeOrder := orders.Get(orderKey).(*plimit.Order)
	treeOrderSnapshot := *treeOrder
	treeOrder.SetStatus(plimit.OrderStatusExpired)
	eq(treeOrderSnapshot, *lo.GetOrder(id3))
	eq(plimit.OrderStatusCancelled, orders.Get(orderKey).(*plimit.Order).Status())

	// Both exposed indexes reject writes.
	aborts(cur, "", func() {
		orders.Set(orderKey, lo.GetOrder(id3))
	})
	aborts(cur, "", func() {
		orders.Remove(orderKey)
	})
	ownerKey := plimit.OwnerOrderKey(aliceAddr, id3)
	aborts(cur, "", func() {
		ownerOrders.Set(ownerKey, id3)
	})
	aborts(cur, "", func() {
		ownerOrders.Remove(ownerKey)
	})
	eq(7, orders.Size())
	eq(7, ownerOrders.Size())
	eq(plimit.OrderStatusCancelled, lo.GetOrder(id3).Status())
	eq(uint64(3), ownerOrders.Get(ownerKey).(uint64))
}

func globalOrderPage(startAfterID uint64, count int) []uint64 {
	page := make([]uint64, 0, count)
	lo.GetOrders().Iterate(plimit.OrderKey(startAfterID), "", func(key string, value any) bool {
		order := value.(*plimit.Order)
		eq(plimit.OrderKey(order.ID()), key)
		if order.ID() <= startAfterID {
			return false
		}
		page = append(page, order.ID())
		return len(page) == count
	})
	return page
}

func ownerOrderPage(owner address, startAfterID uint64, count int) []uint64 {
	prefix := plimit.OwnerOrderPrefix(owner)
	page := make([]uint64, 0, count)
	lo.GetOrdersByOwner().Iterate(
		plimit.OwnerOrderKey(owner, startAfterID),
		plimit.PrefixEnd(prefix),
		func(key string, value any) bool {
			orderID := value.(uint64)
			eq(plimit.OwnerOrderKey(owner, orderID), key)
			if orderID <= startAfterID {
				return false
			}
			page = append(page, orderID)
			return len(page) == count
		},
	)
	return page
}

func assertIDs(want []uint64, got []uint64) {
	if len(want) != len(got) {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
	for i, id := range want {
		eq(id, got[i])
	}
}

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}
