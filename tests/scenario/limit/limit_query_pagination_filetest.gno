// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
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

	println("[SCENARIO] 1. Create seven Alice and Bob orders for global and owner pagination")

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

	h.Eq(uint64(1), id1)
	h.Eq(uint64(2), id2)
	h.Eq(uint64(3), id3)
	h.Eq(uint64(4), id4)
	h.Eq(uint64(5), id5)
	h.Eq(uint64(6), id6)
	h.Eq(uint64(7), id7)
	h.Info("pagination orders created", "alice_order_1", id1, "bob_order_2", id2, "alice_order_3", id3, "bob_order_4", id4, "alice_order_5", id5, "bob_order_6", id6, "alice_order_7", id7, "alice_input_debit", aliceFooBefore-foo.BalanceOf(aliceAddr), "bob_input_debit", bobFooBefore-foo.BalanceOf(bobAddr), "input_escrow", foo.BalanceOf(lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id1)
	h.PrintEscrow()

	println("[SCENARIO] 2. Cancel IDs 3 and 4 and confirm live-order counts")
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), id3))
	h.Eq(true, lo.GetOrder(id3) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id3)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, id3)))
	testing.SetRealm(bobRealm)
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), id4))
	h.Eq(true, lo.GetOrder(id4) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id4)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(bobAddr, id4)))
	h.Eq(aliceFooBefore-3000, foo.BalanceOf(aliceAddr))
	h.Eq(bobFooBefore-2000, foo.BalanceOf(bobAddr))
	h.Info("cancelled-order pagination state", "cancelled_alice_id", id3, "cancelled_bob_id", id4, "alice_input_debit", aliceFooBefore-foo.BalanceOf(aliceAddr), "bob_input_debit", bobFooBefore-foo.BalanceOf(bobAddr), "alice_live_orders", len(ownerOrderPage(aliceAddr, 0, 10)), "bob_live_orders", len(ownerOrderPage(bobAddr, 0, 10)), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
	h.PrintOrder(id3)
	h.PrintOrder(id4)
	h.PrintEscrow()

	println("[SCENARIO] 3. Global and owner pages advance by cursor across deleted IDs")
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
	h.Info("measured pagination pages", "globalAfter0", globalOrderPage(0, 3), "globalAfter3", globalOrderPage(3, 3),
		"globalAfter5", globalOrderPage(5, 3), "aliceAfter0", ownerOrderPage(aliceAddr, 0, 2),
		"aliceAfter3", ownerOrderPage(aliceAddr, 3, 2), "bobAfter0", ownerOrderPage(bobAddr, 0, 1),
		"bobAfter4", ownerOrderPage(bobAddr, 4, 2))
	assertIDs([]uint64{}, ownerOrderPage(testutils.TestAddress("query-empty"), 0, 10))

	orders := lo.GetOrders()
	ownerOrders := lo.GetOrdersByOwner()

	h.Eq(5, orders.Size())
	h.Eq(5, ownerOrders.Size())
	h.Eq(false, orders.Has(plimit.OrderKey(id3)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, id3)))
	h.Eq(false, orders.Has(plimit.OrderKey(id4)))
	h.Eq(false, ownerOrders.Has(plimit.OwnerOrderKey(bobAddr, id4)))
	h.Eq(true, orders.Has(plimit.OrderKey(id5)))
	h.Eq(true, ownerOrders.Has(plimit.OwnerOrderKey(aliceAddr, id5)))
	h.Eq(true, lo.GetOrder(id3) == nil)
	h.Eq(true, lo.GetOrder(id4) == nil)
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(id5).Status(time.Now().Unix()))
	println("[SCENARIO] 4. Final live indexes contain only the five remaining orders")
	h.Info("final pagination indexes", "global_index", lo.GetOrders().Size(), "owner_index", lo.GetOrdersByOwner().Size(), "alice_page_count", len(ownerOrderPage(aliceAddr, 0, 10)), "bob_page_count", len(ownerOrderPage(bobAddr, 0, 10)), "alice_input_debit", aliceFooBefore-foo.BalanceOf(aliceAddr), "bob_input_debit", bobFooBefore-foo.BalanceOf(bobAddr))
	h.PrintOrder(id5)
	h.PrintEscrow()
}

func globalOrderPage(startAfterID uint64, count int) []uint64 {
	page := make([]uint64, 0, count)

	lo.GetOrders().Iterate(plimit.OrderKey(startAfterID), "", func(key string, value any) bool {
		order := value.(*plimit.Order)
		h.Eq(plimit.OrderKey(order.ID()), key)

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
			h.Eq(plimit.OwnerOrderKey(owner, orderID), key)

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
		h.Eq(id, got[i])
	}
}

// Output:
// [SCENARIO] 1. Create seven Alice and Bob orders for global and owner pagination
// [INFO] pagination orders created alice_order_1=1 bob_order_2=2 alice_order_3=3 bob_order_4=4 alice_order_5=5 bob_order_6=6 alice_order_7=7 alice_input_debit=4000 bob_input_debit=3000 input_escrow=7000 live_global_index=7 live_owner_index=7
// [INFO] order id=1 owner=g1w96k2une94skc6trv4047h6lta047h6lh2n3n4 pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=7 ownerIndex=7
// [INFO] escrow FOO=7000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Cancel IDs 3 and 4 and confirm live-order counts
// [INFO] cancelled-order pagination state cancelled_alice_id=3 cancelled_bob_id=4 alice_input_debit=3000 bob_input_debit=2000 alice_live_orders=3 bob_live_orders=2 live_global_index=5 live_owner_index=5
// [INFO] order id=3 status=removed globalIndex=5 ownerIndex=5
// [INFO] order id=4 status=removed globalIndex=5 ownerIndex=5
// [INFO] escrow FOO=5000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Global and owner pages advance by cursor across deleted IDs
// [INFO] measured pagination pages globalAfter0=[1 2 5] globalAfter3=[5 6 7] globalAfter5=[6 7] aliceAfter0=[1 5] aliceAfter3=[5 7] bobAfter0=[2] bobAfter4=[6]
// [SCENARIO] 4. Final live indexes contain only the five remaining orders
// [INFO] final pagination indexes global_index=5 owner_index=5 alice_page_count=3 bob_page_count=2 alice_input_debit=3000 bob_input_debit=2000
// [INFO] order id=5 owner=g1w96k2une94skc6trv4047h6lta047h6lh2n3n4 pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=15 expiresAt=1234571490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=5 ownerIndex=5
// [INFO] escrow FOO=5000 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
