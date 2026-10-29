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
	h.PrintConfig()

	println("[SCENARIO] 1. Three owners create orders with mixed expiry deadlines")

	for _, owner := range owners {
		foo.Transfer(cross(cur), owner, ownerFunds)
	}

	printFor := time.Now().Unix()

	cases := make([]cleanupCase, 18)
	for i := range cases {
		owner := i % len(owners)
		testing.SetRealm(testing.NewUserRealm(owners[owner]))
		foo.Approve(cross(cur), lo.Address(), maxApprove)

		expires := printFor + 86400
		if i%4 == 1 || i%4 == 3 {
			expires = printFor + 600
		}

		making := int64(1000 + i*7)
		id := lo.CreateOrder(cross(cur), fooPath, barPath, making, making*9/10, 0, expires)
		h.Eq(uint64(i+1), id)
		cases[i] = cleanupCase{id: id, owner: owner, making: making, expires: expires}
	}

	println("[SCENARIO] 2. A pre-cancelled order and an expired partial fill seed the cleanup scan")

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
	h.PrintOrder(cases[3].id)
	h.PrintEscrow()
	testing.SkipHeights(121)
	h.Info("seeded mixed-owner cleanup set", "orders", len(cases), "owners", len(owners),
		"preCancelledID", cases[2].id, "partialExpiredID", cases[3].id,
		"partialFillInput", cases[3].filled, "grossBAR", cases[3].output,
		"pendingFeeBAR", pending, "globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())

	requests := []int{1, 100, 2, 100}

	println("[SCENARIO] 3. The first bounded scan removes each expired order once across multiple pages")

	for pass := 0; pass < 2; pass++ {
		if pass == 1 {
			println("[SCENARIO] 4. A second cleanup pass confirms removed orders cannot be refunded again")
		}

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
			h.Info("cleanup page", "pass", pass+1, "page", pages+1, "requested", requested,
				"ordersRefunded", actualRefunds, "cursor", actualCursor, "globalIndex", lo.GetOrders().Size(),
				"ownerIndex", lo.GetOrdersByOwner().Size(), "FOOcustody", foo.BalanceOf(lo.Address()),
				"pendingFeeBAR", lo.GetPendingExecutionFeeAmount(barPath))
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

		h.Info("cleanup pass complete", "pass", pass+1, "pages", pages, "ordersRefunded", refunds)
	}

	h.Eq(8, lo.GetOrders().Size())
	h.PrintOrder(cases[3].id)
	h.PrintEscrow()
	h.Info("mixed-owner cleanup final state", "survivingFutureOrders", lo.GetOrders().Size(),
		"partialFillInput", cases[3].filled, "FOOcustody", foo.BalanceOf(lo.Address()),
		"pendingFeeBAR", pending, "protocolFeeDelta", bar.BalanceOf(protocol)-protocolBefore,
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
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
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=5
// [SCENARIO] 1. Three owners create orders with mixed expiry deadlines
// [SCENARIO] 2. A pre-cancelled order and an expired partial fill seed the cleanup scan
// [INFO] order id=4 owner=g1vdkx2ctww4cz6ctvd93k2h6lta047h6lwy3pwd pair=FOO>BAR status=PARTIALLY_FILLED making=1021 taking=918 slippageBps=0 executionFeeRate=50 expiresAt=1234568490 filled=400 refunded=0 remaining=621 gross=398 executionFee=1 ownerNet=397 globalIndex=17 ownerIndex=17
// [INFO] escrow FOO=17657 BAR=1 pendingFeeFOO=0 pendingFeeBAR=1
// [INFO] seeded mixed-owner cleanup set orders=18 owners=3 preCancelledID=3 partialExpiredID=4 partialFillInput=400 grossBAR=398 pendingFeeBAR=1 globalIndex=17 ownerIndex=17
// [SCENARIO] 3. The first bounded scan removes each expired order once across multiple pages
// [INFO] cleanup page pass=1 page=1 requested=1 ordersRefunded=0 cursor=1 globalIndex=17 ownerIndex=17 FOOcustody=17657 pendingFeeBAR=1
// [INFO] cleanup page pass=1 page=2 requested=100 ordersRefunded=3 cursor=7 globalIndex=14 ownerIndex=14 FOOcustody=14994 pendingFeeBAR=1
// [INFO] cleanup page pass=1 page=3 requested=2 ordersRefunded=1 cursor=9 globalIndex=13 ownerIndex=13 FOOcustody=13945 pendingFeeBAR=1
// [INFO] cleanup page pass=1 page=4 requested=100 ordersRefunded=3 cursor=14 globalIndex=10 ownerIndex=10 FOOcustody=10714 pendingFeeBAR=1
// [INFO] cleanup page pass=1 page=5 requested=1 ordersRefunded=0 cursor=15 globalIndex=10 ownerIndex=10 FOOcustody=10714 pendingFeeBAR=1
// [INFO] cleanup page pass=1 page=6 requested=100 ordersRefunded=2 cursor=0 globalIndex=8 ownerIndex=8 FOOcustody=8490 pendingFeeBAR=1
// [INFO] cleanup pass complete pass=1 pages=6 ordersRefunded=9
// [SCENARIO] 4. A second cleanup pass confirms removed orders cannot be refunded again
// [INFO] cleanup page pass=2 page=1 requested=1 ordersRefunded=0 cursor=1 globalIndex=8 ownerIndex=8 FOOcustody=8490 pendingFeeBAR=1
// [INFO] cleanup page pass=2 page=2 requested=100 ordersRefunded=0 cursor=13 globalIndex=8 ownerIndex=8 FOOcustody=8490 pendingFeeBAR=1
// [INFO] cleanup page pass=2 page=3 requested=2 ordersRefunded=0 cursor=0 globalIndex=8 ownerIndex=8 FOOcustody=8490 pendingFeeBAR=1
// [INFO] cleanup pass complete pass=2 pages=3 ordersRefunded=0
// [INFO] order id=4 status=removed globalIndex=8 ownerIndex=8
// [INFO] escrow FOO=8490 BAR=1 pendingFeeFOO=0 pendingFeeBAR=1
// [INFO] mixed-owner cleanup final state survivingFutureOrders=8 partialFillInput=400 FOOcustody=8490 pendingFeeBAR=1 protocolFeeDelta=0 globalIndex=8 ownerIndex=8
