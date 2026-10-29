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

type cleanupMixedState struct {
	cases                   []cleanupCase
	pending, protocolBefore int64
	protocol, routerAddr    address
	cleaner                 address
}

func main(cur realm) {
	state := setupCleanupMixedOwners(cur)
	state.cases = createMixedOwnerOrders(cur)
	seedMixedOwnerCleanup(cur, state)
	firstMixedOwnerCleanupPass(cur, state)
	secondMixedOwnerCleanupPass(cur, state)
	verifyMixedOwnerCleanupFinalState(state)
	println("[SCENARIO] done")
}

func setupCleanupMixedOwners(cur realm) *cleanupMixedState {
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
	h.RegisterName(admin, "admin")
	h.RegisterName(owners[0], "alice")
	h.RegisterName(owners[1], "bob")
	h.RegisterName(owners[2], "carol")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(cleaner, "outsider")
	h.PrintConfig()

	for _, owner := range owners {
		foo.Transfer(cross(cur), owner, ownerFunds)
	}

	return &cleanupMixedState{
		protocol:   protocol,
		routerAddr: routerAddr,
		cleaner:    cleaner,
	}
}

func createMixedOwnerOrders(cur realm) []cleanupCase {
	println("[SCENARIO] 1. Three owners create orders with mixed expiry deadlines")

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
		id := h.Create(0, cur, fooPath, barPath, making, making*9/10, 0, expires)
		h.Eq(uint64(i+1), id)
		cases[i] = cleanupCase{id: id, owner: owner, making: making, expires: expires}
	}

	println()

	return cases
}

func seedMixedOwnerCleanup(cur realm, state *cleanupMixedState) {
	println("[SCENARIO] 2. A pre-cancelled order and an expired partial fill seed the cleanup scan")

	// One future order has already been cancelled before the keeper scans.
	testing.SetRealm(testing.NewUserRealm(owners[state.cases[2].owner]))
	h.Eq(state.cases[2].making, h.Cancel(0, cur, state.cases[2].id))
	state.cases[2].removed = true

	// The expired set includes a partial order with an unforwarded BAR execution fee.
	testing.SetRealm(testing.NewUserRealm(access.MustGetAddress(prbac.ROLE_ADMIN.String())))
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("cleanup-keeper")))

	input, output := h.Execute(0, cur, state.cases[3].id, 400, fooPath+":"+barPath+":500", "100")
	h.Eq(int64(400), input)
	state.cases[3].filled = input
	state.cases[3].output = output

	state.cases[3].fee = h.FeeFor(output, lo.GetOrder(state.cases[3].id).ExecutionFeeRate())
	if state.cases[3].fee <= 0 {
		panic("partial order must retain a positive pending execution fee")
	}

	state.pending = state.cases[3].fee
	state.protocolBefore = bar.BalanceOf(state.protocol)
	assertCleanupState(state.cases, state.pending, state.protocolBefore, state.protocol, state.routerAddr)
	testing.SkipHeights(121)
	h.Info("mixed-owner scan seeded")
	h.Detail("orders submitted", len(state.cases))
	h.Detail("owners", len(owners))
	println()
}

func firstMixedOwnerCleanupPass(cur realm, state *cleanupMixedState) {
	println("[SCENARIO] 3. The first bounded scan removes each expired order once across multiple pages")

	refunds := runMixedOwnerCleanupPass(cur, 0, state)
	h.Eq(9, refunds)
	println()
}

func secondMixedOwnerCleanupPass(cur realm, state *cleanupMixedState) {
	println("[SCENARIO] 4. A second cleanup pass confirms removed orders cannot be refunded again")

	refunds := runMixedOwnerCleanupPass(cur, 1, state)
	h.Eq(0, refunds)
	println()
}

func runMixedOwnerCleanupPass(cur realm, pass int, state *cleanupMixedState) int {
	requests := []int{1, 100, 2, 100}
	cursor := uint64(0)
	pages, refunds := 0, 0

	for {
		requested := requests[pages%len(requests)]

		limit := requested
		if limit > 5 {
			limit = 5
		}

		expectedRefunds, expectedCursor := modelCleanup(state.cases, cursor, limit, time.Now().Unix())
		testing.SetRealm(testing.NewUserRealm(state.cleaner))

		actualRefunds, actualCursor := h.Cleanup(0, cur, cursor, requested)
		h.Eq(expectedRefunds, actualRefunds)
		h.Eq(expectedCursor, actualCursor)

		if actualCursor != 0 && actualCursor <= cursor {
			panic("cleanup cursor must advance even on a page without refunds")
		}

		assertCleanupState(state.cases, state.pending, state.protocolBefore, state.protocol, state.routerAddr)
		h.Eq(int64(0), foo.BalanceOf(state.cleaner))
		h.Eq(int64(0), bar.BalanceOf(state.cleaner))
		h.Info("cleanup page checked against independent submission model")
		h.Detail("pass", pass+1)
		h.Detail("page", pages+1)
		h.Detail("model scan limit", limit)

		pages++
		refunds += actualRefunds

		cursor = actualCursor
		if cursor == 0 {
			break
		}

		if pages > len(state.cases) {
			panic("cleanup did not exhaust a finite pending-order scan")
		}
	}

	h.Info("cleanup pass complete")
	h.Detail("pass", pass+1)
	h.Detail("pages", pages)
	h.Detail("total refunds", refunds)

	return refunds
}

func verifyMixedOwnerCleanupFinalState(state *cleanupMixedState) {
	h.Eq(8, lo.GetOrders().Size())
	h.PrintOrder(state.cases[3].id)
	h.Info("mixed-owner cleanup final state")
	h.Detail("surviving future orders", lo.GetOrders().Size())
	h.Detail("partial fill input", state.cases[3].filled)
	h.Detail("pending BAR fee", state.pending)
	h.Detail("protocol fee balance change", bar.BalanceOf(state.protocol)-state.protocolBefore)
	println()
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
// [INFO] Limit configuration
//     fees    : execution fee 50 bps
//     amounts : minimum input 100 raw units, dust threshold 100 raw units
//     expiry  : duration 300-2592000s
//     cleanup : at most 5 orders examined per page
// [SCENARIO] 1. Three owners create orders with mixed expiry deadlines
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1007 FOO, minimum output 906 BAR
//     debited : 1007 FOO from bob
//     order   : #2 by bob, FOO -> BAR, OPEN
//     terms   : 1007 FOO for 906 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1007 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2007 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, deposit 1014 FOO, minimum output 912 BAR
//     debited : 1014 FOO from carol
//     order   : #3 by carol, FOO -> BAR, OPEN
//     terms   : 1014 FOO for 912 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1014 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 3 global, 3 owner entries
//     escrow  : 3021 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1021 FOO, minimum output 918 BAR
//     debited : 1021 FOO from alice
//     order   : #4 by alice, FOO -> BAR, OPEN
//     terms   : 1021 FOO for 918 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1021 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 4 global, 4 owner entries
//     escrow  : 4042 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1028 FOO, minimum output 925 BAR
//     debited : 1028 FOO from bob
//     order   : #5 by bob, FOO -> BAR, OPEN
//     terms   : 1028 FOO for 925 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1028 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 5 global, 5 owner entries
//     escrow  : 5070 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, deposit 1035 FOO, minimum output 931 BAR
//     debited : 1035 FOO from carol
//     order   : #6 by carol, FOO -> BAR, OPEN
//     terms   : 1035 FOO for 931 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1035 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 6 global, 6 owner entries
//     escrow  : 6105 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1042 FOO, minimum output 937 BAR
//     debited : 1042 FOO from alice
//     order   : #7 by alice, FOO -> BAR, OPEN
//     terms   : 1042 FOO for 937 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1042 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 7 global, 7 owner entries
//     escrow  : 7147 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1049 FOO, minimum output 944 BAR
//     debited : 1049 FOO from bob
//     order   : #8 by bob, FOO -> BAR, OPEN
//     terms   : 1049 FOO for 944 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1049 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 8 global, 8 owner entries
//     escrow  : 8196 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, deposit 1056 FOO, minimum output 950 BAR
//     debited : 1056 FOO from carol
//     order   : #9 by carol, FOO -> BAR, OPEN
//     terms   : 1056 FOO for 950 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1056 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 9 global, 9 owner entries
//     escrow  : 9252 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1063 FOO, minimum output 956 BAR
//     debited : 1063 FOO from alice
//     order   : #10 by alice, FOO -> BAR, OPEN
//     terms   : 1063 FOO for 956 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1063 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 10 global, 10 owner entries
//     escrow  : 10315 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1070 FOO, minimum output 963 BAR
//     debited : 1070 FOO from bob
//     order   : #11 by bob, FOO -> BAR, OPEN
//     terms   : 1070 FOO for 963 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1070 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 11 global, 11 owner entries
//     escrow  : 11385 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, deposit 1077 FOO, minimum output 969 BAR
//     debited : 1077 FOO from carol
//     order   : #12 by carol, FOO -> BAR, OPEN
//     terms   : 1077 FOO for 969 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1077 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 12 global, 12 owner entries
//     escrow  : 12462 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1084 FOO, minimum output 975 BAR
//     debited : 1084 FOO from alice
//     order   : #13 by alice, FOO -> BAR, OPEN
//     terms   : 1084 FOO for 975 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1084 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 13 global, 13 owner entries
//     escrow  : 13546 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1091 FOO, minimum output 981 BAR
//     debited : 1091 FOO from bob
//     order   : #14 by bob, FOO -> BAR, OPEN
//     terms   : 1091 FOO for 981 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1091 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 14 global, 14 owner entries
//     escrow  : 14637 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, deposit 1098 FOO, minimum output 988 BAR
//     debited : 1098 FOO from carol
//     order   : #15 by carol, FOO -> BAR, OPEN
//     terms   : 1098 FOO for 988 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1098 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 15 global, 15 owner entries
//     escrow  : 15735 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1105 FOO, minimum output 994 BAR
//     debited : 1105 FOO from alice
//     order   : #16 by alice, FOO -> BAR, OPEN
//     terms   : 1105 FOO for 994 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1105 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 16 global, 16 owner entries
//     escrow  : 16840 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1112 FOO, minimum output 1000 BAR
//     debited : 1112 FOO from bob
//     order   : #17 by bob, FOO -> BAR, OPEN
//     terms   : 1112 FOO for 1000 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1112 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 17 global, 17 owner entries
//     escrow  : 17952 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by carol
//     input   : FOO -> BAR, deposit 1119 FOO, minimum output 1007 BAR
//     debited : 1119 FOO from carol
//     order   : #18 by carol, FOO -> BAR, OPEN
//     terms   : 1119 FOO for 1007 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1119 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 18 global, 18 owner entries
//     escrow  : 19071 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. A pre-cancelled order and an expired partial fill seed the cleanup scan
// [INFO] CancelOrder #3 by carol
//     refund  : 1014 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #3 removed
//     indexes : 17 global, 17 owner entries
//     escrow  : 18057 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #4 by keeper
//     input   : requested 400 FOO, routes gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, quotes 100
//     fill    : sold 400 FOO, gross 398 BAR, execution fee 1 BAR
//     owner   : paid 397 BAR to alice, input refund 0 FOO
//     total   : filled 400 FOO, gross 398 BAR, execution fee 1 BAR, remaining 621 FOO
//     order   : #4 by alice, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1021 FOO for 918 BAR, slippage 0 bps, execution fee 50 bps, expires at 1234568490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 621 FOO
//     output  : gross 398 BAR, execution fee 1 BAR, owner net 397 BAR
//     indexes : 17 global, 17 owner entries
//     escrow  : 17657 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] mixed-owner scan seeded
//     orders submitted: 18
//     owners  : 3
//
// [SCENARIO] 3. The first bounded scan removes each expired order once across multiple pages
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #0, requested 1 orders
//     result  : 0 orders refunded, next cursor 1
//     indexes : 17 global, 17 owner entries
//     escrow  : 17657 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 1
//     page    : 1
//     model scan limit: 1
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #1, requested 100 orders
//     result  : 3 orders refunded, next cursor 7
//     indexes : 14 global, 14 owner entries
//     escrow  : 14994 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 1
//     page    : 2
//     model scan limit: 5
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #7, requested 2 orders
//     result  : 1 orders refunded, next cursor 9
//     indexes : 13 global, 13 owner entries
//     escrow  : 13945 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 1
//     page    : 3
//     model scan limit: 2
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #9, requested 100 orders
//     result  : 3 orders refunded, next cursor 14
//     indexes : 10 global, 10 owner entries
//     escrow  : 10714 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 1
//     page    : 4
//     model scan limit: 5
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #14, requested 1 orders
//     result  : 0 orders refunded, next cursor 15
//     indexes : 10 global, 10 owner entries
//     escrow  : 10714 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 1
//     page    : 5
//     model scan limit: 1
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #15, requested 100 orders
//     result  : 2 orders refunded, next cursor 0
//     indexes : 8 global, 8 owner entries
//     escrow  : 8490 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 1
//     page    : 6
//     model scan limit: 5
// [INFO] cleanup pass complete
//     pass    : 1
//     pages   : 6
//     total refunds: 9
//
// [SCENARIO] 4. A second cleanup pass confirms removed orders cannot be refunded again
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #0, requested 1 orders
//     result  : 0 orders refunded, next cursor 1
//     indexes : 8 global, 8 owner entries
//     escrow  : 8490 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 2
//     page    : 1
//     model scan limit: 1
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #1, requested 100 orders
//     result  : 0 orders refunded, next cursor 13
//     indexes : 8 global, 8 owner entries
//     escrow  : 8490 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 2
//     page    : 2
//     model scan limit: 5
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #13, requested 2 orders
//     result  : 0 orders refunded, next cursor 0
//     indexes : 8 global, 8 owner entries
//     escrow  : 8490 FOO, 1 BAR
//     pending : 0 FOO / 1 BAR execution fees
// [INFO] cleanup page checked against independent submission model
//     pass    : 2
//     page    : 3
//     model scan limit: 2
// [INFO] cleanup pass complete
//     pass    : 2
//     pages   : 3
//     total refunds: 0
//
//     order   : #4 removed
//     indexes : 8 global, 8 owner entries
// [INFO] mixed-owner cleanup final state
//     surviving future orders: 8
//     partial fill input: 400
//     pending BAR fee: 1
//     protocol fee balance change: 0
//
// [SCENARIO] done
