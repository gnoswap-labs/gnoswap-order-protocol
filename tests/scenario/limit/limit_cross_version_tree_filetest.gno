// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	rotree "gno.land/p/nt/bptree/rotree/v0"
	testutils "gno.land/p/nt/testutils/v0"
	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	implv1 "gno.land/r/gnoswap/order/limit/impl/v1"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/onbloc/foo"
)

const treeOrderCount = 2*plimit.DefaultBPTreeFanout + 1
const treeFooPath = "gno.land/r/onbloc/foo.FOO"
const treeBarPath = "gno.land/r/onbloc/bar.BAR"

var treeAdmin = access.MustGetAddress(prbac.ROLE_ADMIN.String())
var treeOwner = testutils.TestAddress("version-tree-owner")

type crossVersionTreeState struct {
	v0View, v1View *rotree.ReadOnlyTree
	ownerStart     int64
}

func main(cur realm) {
	state := setupCrossVersionTrees(cur)
	growV0Indexes(cur, state)
	churnForeignIndexesOnV1(cur, state)
	readRetainedViewsAfterRollback(cur, state)
	removeForeignTreeBranchesOnV0(cur, state)
	println("[SCENARIO] done")
}

func setupCrossVersionTrees(cur realm) *crossVersionTreeState {
	h.RegisterName(treeAdmin, "admin")
	h.RegisterName(treeOwner, "owner")
	testing.SetRealm(testing.NewUserRealm(treeAdmin))
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, treeFooPath, treeOwner, int64(2*treeOrderCount)*1000)
	testing.SetRealm(testing.NewUserRealm(treeOwner))
	foo.Approve(cross(cur), lo.Address(), int64(2*treeOrderCount)*1000)

	return &crossVersionTreeState{ownerStart: foo.BalanceOf(treeOwner)}
}

func growV0Indexes(cur realm, state *crossVersionTreeState) {
	println("[SCENARIO] 1. V0 grows both indexes beyond the tree fanout and retains its read-only callback")

	for i := 1; i <= treeOrderCount; i++ {
		id := lo.CreateOrder(cross(cur), treeFooPath, treeBarPath, 1000, 900, 0, time.Now().Unix()+3600, treeFooPath)
		h.Eq(uint64(i), id)
	}

	state.v0View = lo.GetOrders()
	h.Eq(treeOrderCount, state.v0View.Size())
	h.Eq(treeOrderCount, lo.GetOrdersByOwner().Size())
	h.Detail("tree fanout", plimit.DefaultBPTreeFanout)
	h.Detail("V0-created orders", treeOrderCount)
	h.PrintEscrow()
	println()
}

func churnForeignIndexesOnV1(cur realm, state *crossVersionTreeState) {
	println("[SCENARIO] 2. V1 removes V0-created branches and inserts another fanout-spanning set")
	testing.SetRealm(testing.NewUserRealm(treeAdmin))
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v1")
	h.Eq(1, implv1.InitializeCount())
	testing.SetRealm(testing.NewUserRealm(treeOwner))

	for id := uint64(1); id <= uint64(plimit.DefaultBPTreeFanout); id++ {
		h.Eq(int64(1000), lo.CancelOrder(cross(cur), id))
	}

	for i := 1; i <= treeOrderCount; i++ {
		id := lo.CreateOrder(cross(cur), treeFooPath, treeBarPath, 1000, 900, 0, time.Now().Unix()+3600, treeFooPath)
		h.Eq(uint64(treeOrderCount+i), id)
	}

	state.v1View = lo.GetOrders()
	assertCrossVersionTreeViews(state)
	h.Detail("implementation", lo.GetImplementationPackagePath())
	h.Detail("live orders across both origins", state.v1View.Size())
	h.PrintEscrow()
	println()
}

func readRetainedViewsAfterRollback(cur realm, state *crossVersionTreeState) {
	println("[SCENARIO] 3. Retained V0 and V1 view callbacks still return detached orders after rollback")
	testing.SetRealm(testing.NewUserRealm(treeAdmin))
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v0")
	h.Eq(1, implv1.InitializeCount())
	assertCrossVersionTreeViews(state)

	for _, view := range []*rotree.ReadOnlyTree{state.v0View, state.v1View} {
		for _, id := range []uint64{uint64(plimit.DefaultBPTreeFanout + 1), uint64(treeOrderCount + 1)} {
			order := view.Get(plimit.OrderKey(id)).(*plimit.Order)
			h.Eq(int64(1000), order.RefundInput())
			h.Eq(int64(0), lo.GetOrder(id).RefundedInput())
			h.Eq(int64(1000), view.Get(plimit.OrderKey(id)).(*plimit.Order).RemainingInput())
		}
	}

	h.Info("both retained callbacks clone orders without mutating shared storage")
	println()
}

func assertCrossVersionTreeViews(state *crossVersionTreeState) {
	expectedCount := 2*treeOrderCount - plimit.DefaultBPTreeFanout
	for _, view := range []*rotree.ReadOnlyTree{state.v0View, state.v1View} {
		h.Eq(expectedCount, view.Size())

		seen := 0

		view.Iterate("", "", func(key string, value any) bool {
			id := uint64(plimit.DefaultBPTreeFanout + 1 + seen)
			order := value.(*plimit.Order)
			h.Eq(plimit.OrderKey(id), key)
			h.Eq(id, order.ID())
			h.Eq(int64(1000), order.RemainingInput())
			h.Eq(treeOwner, order.Owner())
			h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(treeOwner, id)))

			seen++

			return false
		})
		h.Eq(expectedCount, seen)
	}

	h.Eq(expectedCount, lo.GetOrdersByOwner().Size())
	h.Eq(int64(expectedCount)*1000, foo.BalanceOf(lo.Address()))
}

func removeForeignTreeBranchesOnV0(cur realm, state *crossVersionTreeState) {
	println("[SCENARIO] 4. V0 removes mixed-origin branches in alternating passes and restores all principal")
	testing.SetRealm(testing.NewUserRealm(treeOwner))

	for parity := 0; parity < 2; parity++ {
		for id := plimit.DefaultBPTreeFanout + 1; id <= 2*treeOrderCount; id++ {
			if id%2 != parity {
				continue
			}

			h.Eq(int64(1000), lo.CancelOrder(cross(cur), uint64(id)))
		}
	}

	h.Eq(0, state.v0View.Size())
	h.Eq(0, state.v1View.Size())
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(state.ownerStart, foo.BalanceOf(treeOwner))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(int64(0), foo.Allowance(treeOwner, lo.Address()))
	h.Detail("refunded owner principal", foo.BalanceOf(treeOwner))
	h.PrintEscrow()
	println()
}

// Output:
// [SCENARIO] 1. V0 grows both indexes beyond the tree fanout and retains its read-only callback
//     tree fanout: 16
//     V0-created orders: 33
//     escrow  : 33000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. V1 removes V0-created branches and inserts another fanout-spanning set
//     implementation: gno.land/r/gnoswap/order/limit/impl/v1
//     live orders across both origins: 50
//     escrow  : 50000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 3. Retained V0 and V1 view callbacks still return detached orders after rollback
// [INFO] both retained callbacks clone orders without mutating shared storage
//
// [SCENARIO] 4. V0 removes mixed-origin branches in alternating passes and restores all principal
//     refunded owner principal: 66000
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
