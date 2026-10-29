package limit

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"

	"gno.land/r/gnoswap/access/v1"
)

func TestUpgradeImplAllowsGovernanceActivation(cur realm, t *testing.T) {
	resetTestState()
	registerVersion(cur, implV0)
	registerVersion(cur, implV1)

	governanceAddr := access.MustGetAddress(prbac.ROLE_GOVERNANCE.String())
	testing.SetRealm(testing.NewUserRealm(governanceAddr))
	UpgradeImpl(cross(cur), implV1)

	uassert.Equal(t, implV1, GetImplementationPackagePath())
}

func TestUpgradeImplRejectsUnknownVersionPreservingState(cur realm, t *testing.T) {
	resetTestState()
	registerVersion(cur, implV0)
	registerVersion(cur, implV1)

	orderStore := NewLimitOrderStore(kvStore)
	seedUpgradeBoundaryState(cur, t, orderStore)

	// Establish a non-default active version before rejecting an unknown path.
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	UpgradeImpl(cross(cur), implV1)
	uassert.Equal(t, implV1, GetImplementationPackagePath())

	unknownPath := proxyPath + "/unregistered"

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsContains(t, cur, "version_manager: initializer not found for package path:"+unknownPath, func() {
		UpgradeImpl(cross(cur), unknownPath)
	})

	uassert.Equal(t, implV1, GetImplementationPackagePath())
	assertUpgradeBoundaryState(t, orderStore)
}

func TestUpgradeImplReactivationRetainsState(cur realm, t *testing.T) {
	resetTestState()
	registerVersion(cur, implV0)
	registerVersion(cur, implV1)

	orderStore := NewLimitOrderStore(kvStore)
	seedUpgradeBoundaryState(cur, t, orderStore)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	UpgradeImpl(cross(cur), implV1)
	assertUpgradeBoundaryState(t, orderStore)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	UpgradeImpl(cross(cur), implV0)

	uassert.Equal(t, implV0, GetImplementationPackagePath())
	assertUpgradeBoundaryState(t, orderStore)
}

func seedUpgradeBoundaryState(cur realm, t *testing.T, orderStore plimit.ILimitOrderStore) {
	owner := address("g1upgradeowner")
	order, err := plimit.NewOrder(7, owner, "in", "out", 20, 3, 0, 4, 100, 200)
	urequire.NoError(t, err)

	orders := newTree()
	orders.Set(plimit.OrderKey(7), order)

	ordersByOwner := newTree()
	ordersByOwner.Set(plimit.OwnerOrderKey(owner, 7), uint64(7))

	pendingExecutionFees := newTree()
	pendingExecutionFees.Set("out", int64(29))

	config := newTestConfig()
	urequire.NoError(t, config.SetExecutionFeeRate(17))
	config.SetDustThreshold(23)

	testing.SetRealm(testing.NewCodeRealm(proxyPath))
	urequire.NoError(t, orderStore.SetOrders(0, cur, orders))
	urequire.NoError(t, orderStore.SetOrdersByOwner(0, cur, ordersByOwner))
	urequire.NoError(t, orderStore.SetPendingExecutionFees(0, cur, pendingExecutionFees))
	urequire.NoError(t, orderStore.SetNextOrderID(0, cur, 9))
	urequire.NoError(t, orderStore.SetConfig(0, cur, config))
}

func assertUpgradeBoundaryState(t *testing.T, orderStore plimit.ILimitOrderStore) {
	orders := orderStore.GetOrders()
	if orders == nil {
		t.Fatalf("orders tree was not retained")
	}

	storedOrder, ok := orders.Get(plimit.OrderKey(7)).(*plimit.Order)
	if !ok || storedOrder.ID() != 7 || storedOrder.MakingAmount() != 20 {
		t.Fatalf("pending order was not retained: got %v", storedOrder)
	}

	ordersByOwner := orderStore.GetOrdersByOwner()
	if ordersByOwner == nil {
		t.Fatalf("owner index was not retained")
	}

	ownerID, ok := ordersByOwner.Get(plimit.OwnerOrderKey(address("g1upgradeowner"), 7)).(uint64)
	if !ok || ownerID != 7 {
		t.Fatalf("owner index = %v, want order ID 7", ownerID)
	}

	pendingExecutionFees := orderStore.GetPendingExecutionFees()
	if pendingExecutionFees == nil {
		t.Fatalf("pending execution fees were not retained")
	}

	feeAmount, ok := pendingExecutionFees.Get("out").(int64)
	if !ok || feeAmount != 29 {
		t.Fatalf("pending execution fee = %d, want 29", feeAmount)
	}

	config := orderStore.GetConfig()
	if config == nil {
		t.Fatalf("config was not retained")
	}

	if orderStore.GetNextOrderID() != 9 || config.ExecutionFeeRate() != 17 || config.DustThreshold() != 23 {
		t.Fatalf("next ID/config not retained: got (%d, %d, %d), want (9, 17, 23)", orderStore.GetNextOrderID(), config.ExecutionFeeRate(), config.DustThreshold())
	}
}
