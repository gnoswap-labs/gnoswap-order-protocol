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
	adminAddr, _   = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm     = testing.NewUserRealm(adminAddr)
	aliceAddr      = testutils.TestAddress("query-alice")
	aliceRealm     = testing.NewUserRealm(aliceAddr)
	bobAddr        = testutils.TestAddress("query-bob")
	bobRealm       = testing.NewUserRealm(bobAddr)
	fooPath        = "gno.land/r/onbloc/foo.FOO"
	barPath        = "gno.land/r/onbloc/bar.BAR"
	id1            uint64
	id2            uint64
	id3            uint64
	id4            uint64
	id5            uint64
	id6            uint64
	id7            uint64
	aliceFooBefore int64
	bobFooBefore   int64
)

func main(cur realm) {
	setup(cur)
	createPaginatedOrders(cur)
	cancelDeletedOrders(cur)
	verifyPaginationPages()
	verifyFinalIndexes()

	println("[SCENARIO] done")
}

func setup(cur realm) {
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())

	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "alice")
	h.RegisterName(bobAddr, "bob")

	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	h.WhitelistPool(0, cur, barPath, fooPath, fee500)
	foo.Transfer(cross(cur), aliceAddr, 10000)
	foo.Transfer(cross(cur), bobAddr, 10000)

	println()
}

func createPaginatedOrders(cur realm) {
	println("[SCENARIO] 1. Create seven Alice and Bob orders for global and owner pagination")

	expiry := time.Now().Unix() + 3600

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	id1 = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bobFooBefore = foo.BalanceOf(bobAddr)
	id2 = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(aliceRealm)

	id3 = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(bobRealm)

	id4 = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(aliceRealm)

	id5 = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(bobRealm)

	id6 = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(aliceRealm)

	id7 = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, expiry)

	h.Eq(uint64(1), id1)
	h.Eq(uint64(2), id2)
	h.Eq(uint64(3), id3)
	h.Eq(uint64(4), id4)
	h.Eq(uint64(5), id5)
	h.Eq(uint64(6), id6)
	h.Eq(uint64(7), id7)

	println()
}

func cancelDeletedOrders(cur realm) {
	println("[SCENARIO] 2. Cancel IDs 3 and 4 and confirm live-order counts")

	testing.SetRealm(aliceRealm)
	h.Eq(int64(1000), h.Cancel(0, cur, id3))
	h.Eq(true, lo.GetOrder(id3) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id3)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, id3)))

	testing.SetRealm(bobRealm)
	h.Eq(int64(1000), h.Cancel(0, cur, id4))
	h.Eq(true, lo.GetOrder(id4) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id4)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(bobAddr, id4)))

	h.Eq(aliceFooBefore-3000, foo.BalanceOf(aliceAddr))
	h.Eq(bobFooBefore-2000, foo.BalanceOf(bobAddr))
	h.Info("cancelled IDs are absent from live owner pagination")
	h.Detail("alice live orders", len(ownerOrderPage(aliceAddr, 0, 10)))
	h.Detail("bob live orders", len(ownerOrderPage(bobAddr, 0, 10)))

	println()
}

func verifyPaginationPages() {
	println("[SCENARIO] 3. Global and owner pages advance by cursor across deleted IDs")

	globalAfter0 := globalOrderPage(0, 3)
	globalAfter3 := globalOrderPage(3, 3)
	globalAfter5 := globalOrderPage(5, 3)
	globalAfter7 := globalOrderPage(7, 3)

	assertIDs([]uint64{1, 2, 5}, globalAfter0)
	assertIDs([]uint64{5, 6, 7}, globalAfter3)
	assertIDs([]uint64{6, 7}, globalAfter5)
	assertIDs([]uint64{}, globalAfter7)

	aliceAfter0 := ownerOrderPage(aliceAddr, 0, 2)
	aliceAfter3 := ownerOrderPage(aliceAddr, 3, 2)
	aliceAfter5 := ownerOrderPage(aliceAddr, 5, 2)
	aliceAfter7 := ownerOrderPage(aliceAddr, 7, 2)
	bobAfter0 := ownerOrderPage(bobAddr, 0, 1)
	bobAfter4 := ownerOrderPage(bobAddr, 4, 2)
	bobAfter6 := ownerOrderPage(bobAddr, 6, 2)

	assertIDs([]uint64{1, 5}, aliceAfter0)
	assertIDs([]uint64{5, 7}, aliceAfter3)
	assertIDs([]uint64{7}, aliceAfter5)
	assertIDs([]uint64{}, aliceAfter7)
	assertIDs([]uint64{2}, bobAfter0)
	assertIDs([]uint64{6}, bobAfter4)
	assertIDs([]uint64{}, bobAfter6)
	assertIDs([]uint64{}, ownerOrderPage(testutils.TestAddress("query-empty"), 0, 10))

	h.Info("measured pagination pages across live and deleted IDs")
	h.Detail("global after 0", globalAfter0)
	h.Detail("global after 3", globalAfter3)
	h.Detail("global after 5", globalAfter5)
	h.Detail("global after 7", globalAfter7)
	h.Detail("alice after 0", aliceAfter0)
	h.Detail("alice after 3", aliceAfter3)
	h.Detail("alice after 5", aliceAfter5)
	h.Detail("alice after 7", aliceAfter7)
	h.Detail("bob after 0", bobAfter0)
	h.Detail("bob after 4", bobAfter4)
	h.Detail("bob after 6", bobAfter6)

	println()
}

func verifyFinalIndexes() {
	println("[SCENARIO] 4. Final live indexes contain only the five remaining orders")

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
	h.Info("final pagination indexes contain five live orders")
	h.Detail("alice page count", len(ownerOrderPage(aliceAddr, 0, 10)))
	h.Detail("bob page count", len(ownerOrderPage(bobAddr, 0, 10)))
	h.Detail("alice input debit", aliceFooBefore-foo.BalanceOf(aliceAddr))
	h.Detail("bob input debit", bobFooBefore-foo.BalanceOf(bobAddr))
	h.PrintOrder(id5)
	h.PrintEscrow()

	println()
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
//
// [SCENARIO] 1. Create seven Alice and Bob orders for global and owner pagination
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from bob
//     order   : #2 by bob, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #3 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 3000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from bob
//     order   : #4 by bob, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 4 global, 4 owner entries
//     escrow  : 4000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #5 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 5 global, 5 owner entries
//     escrow  : 5000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from bob
//     order   : #6 by bob, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 6 global, 6 owner entries
//     escrow  : 6000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #7 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 7 global, 7 owner entries
//     escrow  : 7000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. Cancel IDs 3 and 4 and confirm live-order counts
// [INFO] CancelOrder #3 by alice
//     refund  : 1000 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #3 removed
//     indexes : 6 global, 6 owner entries
//     escrow  : 6000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #4 by bob
//     refund  : 1000 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #4 removed
//     indexes : 5 global, 5 owner entries
//     escrow  : 5000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] cancelled IDs are absent from live owner pagination
//     alice live orders: 3
//     bob live orders: 2
//
// [SCENARIO] 3. Global and owner pages advance by cursor across deleted IDs
// [INFO] measured pagination pages across live and deleted IDs
//     global after 0: [1, 2, 5]
//     global after 3: [5, 6, 7]
//     global after 5: [6, 7]
//     global after 7: []
//     alice after 0: [1, 5]
//     alice after 3: [5, 7]
//     alice after 5: [7]
//     alice after 7: []
//     bob after 0: [2]
//     bob after 4: [6]
//     bob after 6: []
//
// [SCENARIO] 4. Final live indexes contain only the five remaining orders
// [INFO] final pagination indexes contain five live orders
//     alice page count: 3
//     bob page count: 2
//     alice input debit: 3000
//     bob input debit: 2000
//     order   : #5 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 5 global, 5 owner entries
//     escrow  : 5000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
