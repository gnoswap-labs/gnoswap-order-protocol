// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const fooPath = "gno.land/r/onbloc/foo.FOO"
const barPath = "gno.land/r/onbloc/bar.BAR"
const ownerFunds int64 = 100000
const maxApprove int64 = 9223372036854775806

var owners = []address{
	testutils.TestAddress("cleanup-alice"),
	testutils.TestAddress("cleanup-bob"),
	testutils.TestAddress("cleanup-carol"),
}

type cleanupCase struct {
	id      uint64
	owner   int
	making  int64
	expires int64
	filled  int64
	output  int64
	fee     int64
	removed bool
}

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	keeperAddr := testutils.TestAddress("cleanup-keeper")
	cleaner := testutils.TestAddress("cleanup-outsider")
	protocol := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	routerAddr := access.MustGetAddress(prbac.ROLE_ROUTER.String())

	testing.SetRealm(testing.NewUserRealm(admin))
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(cross(cur), barPath, fooPath, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, admin, "")
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	router.SetSwapFee(cross(cur), 0)
	lo.SetMaxCleanupBatchSize(cross(cur), 5)
	lo.SetExecutionFeeRate(cross(cur), 50)

	for _, owner := range owners {
		foo.Transfer(cross(cur), owner, ownerFunds)
	}

	printFor := time.Now().Unix()

	cases := make([]cleanupCase, 18)
	for i := range cases {
		owner := i % len(owners)
		testing.SetRealm(testing.NewUserRealm(owners[owner]))
		foo.Approve(cross(cur), lo.Address(), maxApprove)

		expires := int64(0)
		if i%4 == 1 || i%4 == 3 {
			expires = printFor + 600
		} else if i%4 == 2 {
			expires = printFor + 3600
		}

		making := int64(1000 + i*7)
		id := lo.CreateOrder(cross(cur), fooPath, barPath, making, making*9/10, 0, expires)
		h.Eq(uint64(i+1), id)
		cases[i] = cleanupCase{id: id, owner: owner, making: making, expires: expires}
	}

	println("[SCENARIO] Mixed-owner cleanup refunds only expired remaining principal and preserves pending output fees")

	// One future order has already been cancelled before the keeper scans.
	testing.SetRealm(testing.NewUserRealm(owners[cases[2].owner]))
	h.Eq(cases[2].making, lo.CancelOrder(cross(cur), cases[2].id))
	cases[2].removed = true

	// The expired set includes a partial order with an unforwarded BAR execution fee.
	testing.SetRealm(testing.NewUserRealm(admin))
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(testing.NewUserRealm(keeperAddr))

	input, output := lo.ExecuteOrder(cross(cur), cases[3].id, 400, fooPath+":"+barPath+":500", "100")
	h.Eq(int64(400), input)
	cases[3].filled = input
	cases[3].output = output

	cases[3].fee = h.FeeFor(output, lo.GetOrder(cases[3].id).ExecutionFeeRate())
	if cases[3].fee <= 0 {
		panic("partial order must retain a positive pending execution fee")
	}

	pending := cases[3].fee
	protocolBefore := bar.BalanceOf(protocol)
	assertCleanupState(cases, pending, protocolBefore, protocol, routerAddr)
	testing.SkipHeights(121)
	println("[INFO] seeded orders", len(cases), "owners", len(owners), "pre-cancelled ID", cases[2].id, "partial expired ID", cases[3].id, "pending BAR", pending)

	requests := []int{1, 100, 2, 100}

	for pass := 0; pass < 2; pass++ {
		cursor := uint64(0)

		pages, refunds := 0, 0
		for {
			requested := requests[pages%len(requests)]

			limit := requested
			if limit > 5 {
				limit = 5
			}

			expectedRefunds, expectedCursor := modelCleanup(cases, cursor, limit, time.Now().Unix())

			testing.SetRealm(testing.NewUserRealm(cleaner))

			actualRefunds, actualCursor := lo.CleanupExpiredOrders(cross(cur), cursor, requested)
			h.Eq(expectedRefunds, actualRefunds)
			h.Eq(expectedCursor, actualCursor)

			if actualCursor != 0 && actualCursor <= cursor {
				panic("cleanup cursor must advance even on a page without refunds")
			}

			assertCleanupState(cases, pending, protocolBefore, protocol, routerAddr)
			h.Eq(int64(0), foo.BalanceOf(cleaner))
			h.Eq(int64(0), bar.BalanceOf(cleaner))
			println("[INFO] pass/page", pass+1, pages+1, "requested", requested, "refunded", actualRefunds, "cursor", actualCursor, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "FOO custody", foo.BalanceOf(lo.Address()), "pending BAR execution fee", lo.GetPendingExecutionFeeAmount(barPath))
			pages++
			refunds += actualRefunds

			cursor = actualCursor
			if cursor == 0 {
				break
			}

			if pages > len(cases) {
				panic("cleanup did not exhaust a finite pending-order scan")
			}
		}

		if pass == 0 {
			h.Eq(9, refunds)
		} else {
			h.Eq(0, refunds)
		}

		println("[EXPECTED] completed scan pass", pass+1, "pages", pages, "refunded orders", refunds)
	}

	h.Eq(8, lo.GetOrders().Size())
	println("[RESULT] surviving future/no-expiry orders", lo.GetOrders().Size(), "expired partial fill", cases[3].filled, "remaining FOO custody", foo.BalanceOf(lo.Address()), "pending BAR preserved", pending, "ProtocolFee balance unchanged", bar.BalanceOf(protocol)-protocolBefore)
}

// The oracle uses the original submission list, not the contract's index or cursor.
func modelCleanup(cases []cleanupCase, start uint64, limit int, now int64) (int, uint64) {
	scanned, refunds := 0, 0
	last := uint64(0)

	for i := range cases {
		if cases[i].removed || cases[i].id <= start {
			continue
		}

		if scanned == limit {
			return refunds, last
		}

		scanned++

		last = cases[i].id
		if cases[i].expires != 0 && cases[i].expires <= now {
			cases[i].removed = true
			refunds++
		}
	}

	return refunds, 0
}

func assertCleanupState(cases []cleanupCase, pending, protocolBefore int64, protocol, routerAddr address) {
	var held, spent, paid [3]int64

	live, totalHeld := 0, int64(0)

	for _, expected := range cases {
		spent[expected.owner] += expected.filled
		paid[expected.owner] += expected.output - expected.fee

		order := lo.GetOrder(expected.id)
		if expected.removed {
			h.Eq(true, order == nil)
			h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(expected.id)))
			h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[expected.owner], expected.id)))

			continue
		}

		if order == nil {
			panic("cleanup removed a live order outside its expired scan selection")
		}

		live++
		remaining := expected.making - expected.filled
		held[expected.owner] += remaining
		totalHeld += remaining

		h.Eq(owners[expected.owner], order.Owner())
		h.Eq(expected.making, order.MakingAmount())
		h.Eq(expected.expires, order.ExpiresAt())
		h.Eq(expected.filled, order.FilledInput())
		h.Eq(remaining, order.RemainingInput())
		h.Eq(expected.output, order.GrossOutput())
		h.Eq(expected.fee, order.ExecutionFee())
		h.Eq(int64(0), order.RefundedInput())
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expected.id)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(owners[expected.owner], expected.id)))
	}

	for i, owner := range owners {
		h.Eq(ownerFunds-held[i]-spent[i], foo.BalanceOf(owner))
		h.Eq(paid[i], bar.BalanceOf(owner))
	}

	h.Eq(live, lo.GetOrders().Size())
	h.Eq(live, lo.GetOrdersByOwner().Size())
	h.Eq(totalHeld, foo.BalanceOf(lo.Address()))
	h.Eq(pending, bar.BalanceOf(lo.Address()))
	h.Eq(pending, lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(protocolBefore, bar.BalanceOf(protocol))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), foo.Allowance(lo.Address(), protocol))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocol))
}

// Output:
// [SCENARIO] Mixed-owner cleanup refunds only expired remaining principal and preserves pending output fees
// [INFO] seeded orders 18 owners 3 pre-cancelled ID 3 partial expired ID 4 pending BAR 1
// [INFO] pass/page 1 1 requested 1 refunded 0 cursor 1 live indexes 17 17 FOO custody 17657 pending BAR execution fee 1
// [INFO] pass/page 1 2 requested 100 refunded 3 cursor 7 live indexes 14 14 FOO custody 14994 pending BAR execution fee 1
// [INFO] pass/page 1 3 requested 2 refunded 1 cursor 9 live indexes 13 13 FOO custody 13945 pending BAR execution fee 1
// [INFO] pass/page 1 4 requested 100 refunded 3 cursor 14 live indexes 10 10 FOO custody 10714 pending BAR execution fee 1
// [INFO] pass/page 1 5 requested 1 refunded 0 cursor 15 live indexes 10 10 FOO custody 10714 pending BAR execution fee 1
// [INFO] pass/page 1 6 requested 100 refunded 2 cursor 0 live indexes 8 8 FOO custody 8490 pending BAR execution fee 1
// [EXPECTED] completed scan pass 1 pages 6 refunded orders 9
// [INFO] pass/page 2 1 requested 1 refunded 0 cursor 1 live indexes 8 8 FOO custody 8490 pending BAR execution fee 1
// [INFO] pass/page 2 2 requested 100 refunded 0 cursor 13 live indexes 8 8 FOO custody 8490 pending BAR execution fee 1
// [INFO] pass/page 2 3 requested 2 refunded 0 cursor 0 live indexes 8 8 FOO custody 8490 pending BAR execution fee 1
// [EXPECTED] completed scan pass 2 pages 3 refunded orders 0
// [RESULT] surviving future/no-expiry orders 8 expired partial fill 400 remaining FOO custody 8490 pending BAR preserved 1 ProtocolFee balance unchanged 0
