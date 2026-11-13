// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/p/nt/grc20/v0"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/nt/grc20reg/v0"
)

func main(cur realm) {
	owner := testutils.TestAddress("shortfall-owner")
	cleaner := testutils.TestAddress("shortfall-cleaner")

	h.RegisterName(owner, "owner")
	h.RegisterName(cleaner, "cleaner")

	println("[SCENARIO] 1. The owner escrows three orders across two factory tokens")

	input, ledger := grc20.NewToken("Cleanup Input", "CLIN", 6, 0, cur)
	inputKey := grc20reg.Register(cross(cur), input, "")
	other, otherLedger := grc20.NewToken("Cleanup Other", "CLOTHER", 6, 1, cur)
	otherKey := grc20reg.Register(cross(cur), other, "")

	mustSucceed(ledger.Mint(owner, 300))
	mustSucceed(otherLedger.Mint(owner, 100))

	testing.SetRealm(testing.NewUserRealm(access.MustGetAddress(prbac.ROLE_ADMIN.String())))
	h.RegisterFeeCaller(0, cur)

	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), inputKey, otherKey, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	h.WhitelistPool(0, cur, inputKey, otherKey, 500)

	testing.SetRealm(testing.NewUserRealm(owner))
	approve(cross(cur), ledger, 300)
	approve(cross(cur), otherLedger, 100)

	expires := time.Now().Unix() + 600
	shortID := h.Create(0, cur, inputKey, otherKey, 200, 100, 0, expires)
	smallID := h.Create(0, cur, inputKey, otherKey, 100, 100, 0, expires)
	otherID := h.Create(0, cur, otherKey, inputKey, 100, 100, 0, expires)
	before := *lo.GetOrder(shortID)

	printBalances(input, other, owner, cleaner)
	println()

	println("[SCENARIO] 2. An issuer burn leaves the first refund underfunded but the smaller refund succeeds")
	mustSucceed(ledger.Burn(lo.Address(), 150))
	testing.SkipHeights(121)
	testing.SetRealm(testing.NewUserRealm(cleaner))

	h.Info("Expired order before cleanup")
	h.Detail("burned CLIN", 150)
	h.Detail("refund required", lo.GetOrder(shortID).RemainingInput())
	h.Detail("available CLIN", input.BalanceOf(lo.Address()))
	h.PrintOrder(shortID)

	count, cursor := cleanup(0, cur, 0, 2)
	h.Eq(1, count)
	h.Eq(smallID, cursor)
	h.Eq(before, *lo.GetOrder(shortID))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(shortID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owner, shortID)))
	h.Eq(true, lo.GetOrder(smallID) == nil)
	h.Eq(int64(100), input.BalanceOf(owner))
	h.Eq(int64(50), input.BalanceOf(lo.Address()))
	h.Info("The skipped order and both indexes are unchanged")
	h.PrintOrder(shortID)
	h.PrintOrder(smallID)
	printBalances(input, other, owner, cleaner)
	println()

	println("[SCENARIO] 3. Resuming after the removed cursor refunds the other token")

	count, cursor = cleanup(0, cur, cursor, 2)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(otherID) == nil)
	h.Eq(int64(100), other.BalanceOf(owner))
	h.Eq(int64(0), other.BalanceOf(lo.Address()))
	h.Info("The other-token order is removed while the skipped order remains")
	h.PrintOrder(otherID)
	h.PrintOrder(shortID)
	printBalances(input, other, owner, cleaner)
	println()

	println("[SCENARIO] 4. Restoring escrow allows a fresh scan to refund the skipped order")

	mustSucceed(ledger.Mint(lo.Address(), 150))
	h.Info("Issuer restores the missing escrow")
	h.Detail("restored CLIN", 150)
	h.Detail("available CLIN", input.BalanceOf(lo.Address()))

	count, cursor = cleanup(0, cur, 0, 2)
	h.Eq(1, count)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(shortID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(int64(300), input.BalanceOf(owner))
	h.Eq(int64(0), input.BalanceOf(lo.Address()))
	h.Eq(int64(0), input.BalanceOf(cleaner))
	h.Eq(int64(0), other.BalanceOf(cleaner))

	h.Info("The restored order is removed and the cleaner receives no funds")
	h.PrintOrder(shortID)
	printBalances(input, other, owner, cleaner)
	println()

	println("[SCENARIO] 5. A second scan cannot refund any order twice")

	count, cursor = cleanup(0, cur, 0, 2)
	h.Eq(0, count)
	h.Eq(uint64(0), cursor)
	h.Eq(int64(300), input.BalanceOf(owner))
	h.Info("All escrow is returned exactly once")
	printBalances(input, other, owner, cleaner)
	println()
	println("[SCENARIO] done")
}

func cleanup(_ int, rlm realm, afterID uint64, maxOrders int) (int, uint64) {
	count, cursor := lo.CleanupExpiredOrders(cross(rlm), afterID, maxOrders)
	h.Info("CleanupExpiredOrders by " + h.Name(rlm.Address()))
	h.Detail("after order", afterID)
	h.Detail("requested", maxOrders)
	h.Detail("refunded", count)
	h.Detail("next cursor", cursor)
	h.Detail("global index", lo.GetOrders().Size())
	h.Detail("owner index", lo.GetOrdersByOwner().Size())

	return count, cursor
}

func printBalances(input, other *grc20.Token, owner, cleaner address) {
	h.Info("Factory-token balances (raw units)")
	h.Detail("owner CLIN", input.BalanceOf(owner))
	h.Detail("owner CLOTHER", other.BalanceOf(owner))
	h.Detail("escrow CLIN", input.BalanceOf(lo.Address()))
	h.Detail("escrow CLOTHER", other.BalanceOf(lo.Address()))
	h.Detail("cleaner CLIN", input.BalanceOf(cleaner))
	h.Detail("cleaner CLOTHER", other.BalanceOf(cleaner))
}

func mustSucceed(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func approve(cur realm, ledger *grc20.PrivateLedger, amount int64) {
	mustSucceed(ledger.CallerTeller().Approve(0, cur, lo.Address(), amount))
}

// Output:
// [SCENARIO] 1. The owner escrows three orders across two factory tokens
// [INFO] CreateOrder by owner
//     input   : CLIN -> CLOTHER, deposit 200 CLIN, minimum output 100 CLOTHER
//     debited : 200 CLIN from owner
//     order   : #1 by owner, CLIN -> CLOTHER, OPEN
//     terms   : 200 CLIN for 100 CLOTHER, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 CLIN, refunded 0 CLIN, remaining 200 CLIN
//     output  : gross 0 CLOTHER, execution fee 0 CLOTHER, owner net 0 CLOTHER
//     indexes : 1 global, 1 owner entries
//     escrow  : 200 CLIN, 0 CLOTHER
//     pending : 0 CLIN / 0 CLOTHER execution fees
// [INFO] CreateOrder by owner
//     input   : CLIN -> CLOTHER, deposit 100 CLIN, minimum output 100 CLOTHER
//     debited : 100 CLIN from owner
//     order   : #2 by owner, CLIN -> CLOTHER, OPEN
//     terms   : 100 CLIN for 100 CLOTHER, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 CLIN, refunded 0 CLIN, remaining 100 CLIN
//     output  : gross 0 CLOTHER, execution fee 0 CLOTHER, owner net 0 CLOTHER
//     indexes : 2 global, 2 owner entries
//     escrow  : 300 CLIN, 0 CLOTHER
//     pending : 0 CLIN / 0 CLOTHER execution fees
// [INFO] CreateOrder by owner
//     input   : CLOTHER -> CLIN, deposit 100 CLOTHER, minimum output 100 CLIN
//     debited : 100 CLOTHER from owner
//     order   : #3 by owner, CLOTHER -> CLIN, OPEN
//     terms   : 100 CLOTHER for 100 CLIN, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 CLOTHER, refunded 0 CLOTHER, remaining 100 CLOTHER
//     output  : gross 0 CLIN, execution fee 0 CLIN, owner net 0 CLIN
//     indexes : 3 global, 3 owner entries
//     escrow  : 100 CLOTHER, 300 CLIN
//     pending : 0 CLOTHER / 0 CLIN execution fees
// [INFO] Factory-token balances (raw units)
//     owner CLIN: 0
//     owner CLOTHER: 0
//     escrow CLIN: 300
//     escrow CLOTHER: 100
//     cleaner CLIN: 0
//     cleaner CLOTHER: 0
//
// [SCENARIO] 2. An issuer burn leaves the first refund underfunded but the smaller refund succeeds
// [INFO] Expired order before cleanup
//     burned CLIN: 150
//     refund required: 200
//     available CLIN: 150
//     order   : #1 by owner, CLIN -> CLOTHER, EXPIRED
//     terms   : 200 CLIN for 100 CLOTHER, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 CLIN, refunded 0 CLIN, remaining 200 CLIN
//     output  : gross 0 CLOTHER, execution fee 0 CLOTHER, owner net 0 CLOTHER
//     indexes : 3 global, 3 owner entries
// [INFO] CleanupExpiredOrders by cleaner
//     after order: 0
//     requested: 2
//     refunded: 1
//     next cursor: 2
//     global index: 2
//     owner index: 2
// [INFO] The skipped order and both indexes are unchanged
//     order   : #1 by owner, CLIN -> CLOTHER, EXPIRED
//     terms   : 200 CLIN for 100 CLOTHER, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 CLIN, refunded 0 CLIN, remaining 200 CLIN
//     output  : gross 0 CLOTHER, execution fee 0 CLOTHER, owner net 0 CLOTHER
//     indexes : 2 global, 2 owner entries
//     order   : #2 removed
//     indexes : 2 global, 2 owner entries
// [INFO] Factory-token balances (raw units)
//     owner CLIN: 100
//     owner CLOTHER: 0
//     escrow CLIN: 50
//     escrow CLOTHER: 100
//     cleaner CLIN: 0
//     cleaner CLOTHER: 0
//
// [SCENARIO] 3. Resuming after the removed cursor refunds the other token
// [INFO] CleanupExpiredOrders by cleaner
//     after order: 2
//     requested: 2
//     refunded: 1
//     next cursor: 0
//     global index: 1
//     owner index: 1
// [INFO] The other-token order is removed while the skipped order remains
//     order   : #3 removed
//     indexes : 1 global, 1 owner entries
//     order   : #1 by owner, CLIN -> CLOTHER, EXPIRED
//     terms   : 200 CLIN for 100 CLOTHER, slippage 0 bps, execution fee 15 bps, expires at 1234568490
//     settled : filled 0 CLIN, refunded 0 CLIN, remaining 200 CLIN
//     output  : gross 0 CLOTHER, execution fee 0 CLOTHER, owner net 0 CLOTHER
//     indexes : 1 global, 1 owner entries
// [INFO] Factory-token balances (raw units)
//     owner CLIN: 100
//     owner CLOTHER: 100
//     escrow CLIN: 50
//     escrow CLOTHER: 0
//     cleaner CLIN: 0
//     cleaner CLOTHER: 0
//
// [SCENARIO] 4. Restoring escrow allows a fresh scan to refund the skipped order
// [INFO] Issuer restores the missing escrow
//     restored CLIN: 150
//     available CLIN: 200
// [INFO] CleanupExpiredOrders by cleaner
//     after order: 0
//     requested: 2
//     refunded: 1
//     next cursor: 0
//     global index: 0
//     owner index: 0
// [INFO] The restored order is removed and the cleaner receives no funds
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
// [INFO] Factory-token balances (raw units)
//     owner CLIN: 300
//     owner CLOTHER: 100
//     escrow CLIN: 0
//     escrow CLOTHER: 0
//     cleaner CLIN: 0
//     cleaner CLOTHER: 0
//
// [SCENARIO] 5. A second scan cannot refund any order twice
// [INFO] CleanupExpiredOrders by cleaner
//     after order: 0
//     requested: 2
//     refunded: 0
//     next cursor: 0
//     global index: 0
//     owner index: 0
// [INFO] All escrow is returned exactly once
// [INFO] Factory-token balances (raw units)
//     owner CLIN: 300
//     owner CLOTHER: 100
//     escrow CLIN: 0
//     escrow CLOTHER: 0
//     cleaner CLIN: 0
//     cleaner CLOTHER: 0
//
// [SCENARIO] done
