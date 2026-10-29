// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const fooPath = "gno.land/r/onbloc/foo.FOO"
const barPath = "gno.land/r/onbloc/bar.BAR"
const principal int64 = 100
const initialFunds int64 = 100000
const prefixSize = 128
const expiredSize = 8
const deletedID uint64 = 64

var owners = []address{
	testutils.TestAddress("prefix-alice"),
	testutils.TestAddress("prefix-bob"),
	testutils.TestAddress("prefix-carol"),
}

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	cleaner := testutils.TestAddress("prefix-cleaner")

	testing.SetRealm(testing.NewUserRealm(admin))
	lo.SetMaxCleanupBatchSize(cross(cur), 16)
	h.PrintConfig()

	println("[SCENARIO] 1. Three owners submit a future-expiring prefix and an expired suffix")

	for _, owner := range owners {
		foo.Transfer(cross(cur), owner, initialFunds)
	}

	createdAt := time.Now().Unix()

	for i := 0; i < prefixSize+expiredSize; i++ {
		owner := owners[i%len(owners)]
		testing.SetRealm(testing.NewUserRealm(owner))
		foo.Approve(cross(cur), lo.Address(), principal)

		expires := createdAt + 86400
		if i >= prefixSize {
			expires = createdAt + 600
		}

		id := lo.CreateOrder(cross(cur), fooPath, barPath, principal, 90, 0, expires)
		h.Eq(uint64(i+1), id)
	}

	testing.SetRealm(testing.NewUserRealm(owners[(int(deletedID)-1)%len(owners)]))
	h.Eq(principal, lo.CancelOrder(cross(cur), deletedID))
	testing.SkipHeights(121)
	println("[SCENARIO] 2. The bounded scan advances through live orders and a deleted ID")
	h.Info("submitted cleanup set", "orders", prefixSize+expiredSize, "preCancelledID", deletedID,
		"livePrefix", prefixSize-1, "expiredSuffix", expiredSize,
		"configuredScanBatch", lo.GetConfig().MaxCleanupBatchSize())
	h.PrintOrder(1)
	h.PrintOrder(deletedID)
	h.PrintOrder(uint64(prefixSize + 1))
	h.PrintOrder(uint64(prefixSize + expiredSize))
	h.PrintEscrow()

	cursor := uint64(0)
	refunded := 0

	for page := 1; ; page++ {
		// Build the expected page from submitted IDs, independently of stored trees.
		scanned, expectedRefunds := 0, 0

		last, next := uint64(0), uint64(0)
		for id := cursor + 1; id <= uint64(prefixSize+expiredSize); id++ {
			if id == deletedID {
				continue
			}

			if scanned == 16 {
				next = last
				break
			}

			scanned++

			last = id
			if id > uint64(prefixSize) {
				expectedRefunds++
			}
		}

		testing.SetRealm(testing.NewUserRealm(cleaner))

		count, actualCursor := lo.CleanupExpiredOrders(cross(cur), cursor, 999)
		h.Eq(expectedRefunds, count)
		h.Eq(next, actualCursor)

		refunded += count
		if page <= 7 {
			h.Eq(0, count)

			if actualCursor == 0 || actualCursor <= cursor {
				panic("an all-live page must still advance rather than terminate the cleanup scan")
			}
		}

		assertPrefixState(last)
		h.Info("cleanup page", "page", page, "lastExamined", last, "ordersRefunded", count,
			"cursor", actualCursor, "remainingOrders", lo.GetOrders().Size(),
			"FOOcustody", foo.BalanceOf(lo.Address()))

		cursor = actualCursor
		if cursor == 0 {
			h.Eq(9, page)
			break
		}

		if page > 9 {
			panic("bounded cleanup failed to reach the expired suffix")
		}
	}

	println("[SCENARIO] 3. The expired suffix is refunded exactly once and future orders survive")
	h.Eq(expiredSize, refunded)
	h.Eq(prefixSize-1, lo.GetOrders().Size())
	h.Eq(int64(0), foo.BalanceOf(cleaner))
	h.Eq(int64(0), bar.BalanceOf(cleaner))
	h.PrintOrder(1)
	h.PrintOrder(deletedID)
	h.PrintOrder(uint64(prefixSize + expiredSize))
	h.PrintEscrow()
	h.Info("cleanup final state", "expiredOrdersRefunded", refunded,
		"survivingFutureOrders", lo.GetOrders().Size(), "FOOcustody", foo.BalanceOf(lo.Address()),
		"owner0FOO", foo.BalanceOf(owners[0]), "owner1FOO", foo.BalanceOf(owners[1]),
		"owner2FOO", foo.BalanceOf(owners[2]), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size())
}

func assertPrefixState(lastExamined uint64) {
	var held [3]int64

	live := 0

	for id := uint64(1); id <= uint64(prefixSize+expiredSize); id++ {
		owner := int(id-1) % len(owners)
		removed := id == deletedID || (id > uint64(prefixSize) && id <= lastExamined)

		order := lo.GetOrder(id)
		if removed {
			h.Eq(true, order == nil)
			h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(id)))
			h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[owner], id)))

			continue
		}

		if order == nil {
			panic("cleanup skipped or removed the wrong submitted order")
		}

		live++
		held[owner] += principal
		h.Eq(owners[owner], order.Owner())
		h.Eq(principal, order.RemainingInput())
		h.Eq(int64(0), order.FilledInput())
		h.Eq(int64(0), order.RefundedInput())
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(id)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[owner], id)))

		if id > uint64(prefixSize) {
			h.Eq(plimit.OrderStatusExpired, order.Status(time.Now().Unix()))
		} else {
			h.Eq(plimit.OrderStatusOpen, order.Status(time.Now().Unix()))
		}
	}

	for i, owner := range owners {
		h.Eq(initialFunds-held[i], foo.BalanceOf(owner))
		h.Eq(int64(0), bar.BalanceOf(owner))
	}

	h.Eq(live, lo.GetOrders().Size())
	h.Eq(live, lo.GetOrdersByOwner().Size())
	h.Eq(int64(live)*principal, foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
}

// Output:
// [INFO] config executionFeeRate=15 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=16
// [SCENARIO] 1. Three owners submit a future-expiring prefix and an expired suffix
// [SCENARIO] 2. The bounded scan advances through live orders and a deleted ID
// [INFO] submitted cleanup set orders=136 preCancelledID=64 livePrefix=127 expiredSuffix=8 configuredScanBatch=16
// [INFO] order id=1 owner=g1wpex2enf0qkkzmrfvdj47h6lta047h6ldrhyzv pair=FOO>BAR status=OPEN making=100 taking=90 slippageBps=0 executionFeeRate=15 expiresAt=1234654290 filled=0 refunded=0 remaining=100 gross=0 executionFee=0 ownerNet=0 globalIndex=135 ownerIndex=135
// [INFO] order id=64 status=removed globalIndex=135 ownerIndex=135
// [INFO] order id=129 owner=g1wpex2enf0qkkxctjdak97h6lta047h6lldsn5g pair=FOO>BAR status=EXPIRED making=100 taking=90 slippageBps=0 executionFeeRate=15 expiresAt=1234568490 filled=0 refunded=0 remaining=100 gross=0 executionFee=0 ownerNet=0 globalIndex=135 ownerIndex=135
// [INFO] order id=136 owner=g1wpex2enf0qkkzmrfvdj47h6lta047h6ldrhyzv pair=FOO>BAR status=EXPIRED making=100 taking=90 slippageBps=0 executionFeeRate=15 expiresAt=1234568490 filled=0 refunded=0 remaining=100 gross=0 executionFee=0 ownerNet=0 globalIndex=135 ownerIndex=135
// [INFO] escrow FOO=13500 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] cleanup page page=1 lastExamined=16 ordersRefunded=0 cursor=16 remainingOrders=135 FOOcustody=13500
// [INFO] cleanup page page=2 lastExamined=32 ordersRefunded=0 cursor=32 remainingOrders=135 FOOcustody=13500
// [INFO] cleanup page page=3 lastExamined=48 ordersRefunded=0 cursor=48 remainingOrders=135 FOOcustody=13500
// [INFO] cleanup page page=4 lastExamined=65 ordersRefunded=0 cursor=65 remainingOrders=135 FOOcustody=13500
// [INFO] cleanup page page=5 lastExamined=81 ordersRefunded=0 cursor=81 remainingOrders=135 FOOcustody=13500
// [INFO] cleanup page page=6 lastExamined=97 ordersRefunded=0 cursor=97 remainingOrders=135 FOOcustody=13500
// [INFO] cleanup page page=7 lastExamined=113 ordersRefunded=0 cursor=113 remainingOrders=135 FOOcustody=13500
// [INFO] cleanup page page=8 lastExamined=129 ordersRefunded=1 cursor=129 remainingOrders=134 FOOcustody=13400
// [INFO] cleanup page page=9 lastExamined=136 ordersRefunded=7 cursor=0 remainingOrders=127 FOOcustody=12700
// [SCENARIO] 3. The expired suffix is refunded exactly once and future orders survive
// [INFO] order id=1 owner=g1wpex2enf0qkkzmrfvdj47h6lta047h6ldrhyzv pair=FOO>BAR status=OPEN making=100 taking=90 slippageBps=0 executionFeeRate=15 expiresAt=1234654290 filled=0 refunded=0 remaining=100 gross=0 executionFee=0 ownerNet=0 globalIndex=127 ownerIndex=127
// [INFO] order id=64 status=removed globalIndex=127 ownerIndex=127
// [INFO] order id=136 status=removed globalIndex=127 ownerIndex=127
// [INFO] escrow FOO=12700 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] cleanup final state expiredOrdersRefunded=8 survivingFutureOrders=127 FOOcustody=12700 owner0FOO=95800 owner1FOO=95700 owner2FOO=95800 globalIndex=127 ownerIndex=127
