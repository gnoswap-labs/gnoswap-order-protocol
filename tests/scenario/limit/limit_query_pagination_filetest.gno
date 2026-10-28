// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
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
	println("[SCENARIO] Global and owner Limit order pages skip deleted order IDs")

	eq(int64(1000), lo.CancelOrder(cross(cur), id3))
	eq(true, lo.GetOrder(id3) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(id3)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, id3)))
	testing.SetRealm(bobRealm)
	eq(int64(1000), lo.CancelOrder(cross(cur), id4))
	eq(true, lo.GetOrder(id4) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(id4)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(bobAddr, id4)))
	eq(aliceFooBefore-3000, foo.BalanceOf(aliceAddr))
	eq(bobFooBefore-2000, foo.BalanceOf(bobAddr))
	println("[INFO] after cancellation: global index", lo.GetOrders().Size(), "owner index", lo.GetOrdersByOwner().Size(), "Alice live orders", len(ownerOrderPage(aliceAddr, 0, 10)), "Bob live orders", len(ownerOrderPage(bobAddr, 0, 10)), "input debited", aliceFooBefore-foo.BalanceOf(aliceAddr)+bobFooBefore-foo.BalanceOf(bobAddr))
	println("[EXPECTED] cancelled IDs omitted from global and owner pages:", id3, id4, "global live count", len(globalOrderPage(0, 10)), "Alice", len(ownerOrderPage(aliceAddr, 0, 10)), "Bob", len(ownerOrderPage(bobAddr, 0, 10)))

	// Global pages include live orders only and remain stable after deleted IDs.
	assertIDs([]uint64{1, 2, 5}, globalOrderPage(0, 3))
	assertIDs([]uint64{5, 6, 7}, globalOrderPage(3, 3))
	assertIDs([]uint64{6, 7}, globalOrderPage(5, 3))
	assertIDs([]uint64{}, globalOrderPage(7, 3))

	// Owner pages also continue correctly after deleted cursor IDs.
	assertIDs([]uint64{1, 5}, ownerOrderPage(aliceAddr, 0, 2))
	assertIDs([]uint64{5, 7}, ownerOrderPage(aliceAddr, 3, 2))
	assertIDs([]uint64{7}, ownerOrderPage(aliceAddr, 5, 2))
	assertIDs([]uint64{}, ownerOrderPage(aliceAddr, 7, 2))
	assertIDs([]uint64{2}, ownerOrderPage(bobAddr, 0, 1))
	assertIDs([]uint64{6}, ownerOrderPage(bobAddr, 4, 2))
	assertIDs([]uint64{}, ownerOrderPage(bobAddr, 6, 2))
	assertIDs([]uint64{}, ownerOrderPage(testutils.TestAddress("query-empty"), 0, 10))

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	eq(5, orders.Size())
	eq(5, ownerOrders.Size())
	eq(false, orders.Has(plimit.OrderKey(id3)))
	eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, id3)))
	eq(false, orders.Has(plimit.OrderKey(id4)))
	eq(false, ownerOrders.Has(plimit.OwnerOrderKey(bobAddr, id4)))
	eq(true, orders.Has(plimit.OrderKey(id5)))
	eq(true, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, id5)))
	eq(true, lo.GetOrder(id3) == nil)
	eq(true, lo.GetOrder(id4) == nil)
	eq(plimit.OrderStatusOpen, lo.GetOrder(id5).Status(time.Now().Unix()))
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

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Global and owner Limit order pages skip deleted order IDs
// [INFO] after cancellation: global index 5 owner index 5 Alice live orders 3 Bob live orders 2 input debited 5000
// [EXPECTED] cancelled IDs omitted from global and owner pages: 3 4 global live count 5 Alice 3 Bob 2
