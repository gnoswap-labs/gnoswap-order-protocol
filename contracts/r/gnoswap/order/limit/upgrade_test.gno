package limit

import (
	"chain"
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/p/gnoswap/store/v1"
	"gno.land/p/gnoswap/version_manager/v1"
	rotree "gno.land/p/nt/bptree/rotree/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"

	"gno.land/r/gnoswap/access/v1"
)

const (
	proxyPath = "gno.land/r/gnoswap/order/limit"
	implV0    = "gno.land/r/gnoswap/order/limit/impl/v0"
	implV1    = "gno.land/r/gnoswap/order/limit/impl/v1"
)

var adminAddr = access.MustGetAddress(prbac.ROLE_ADMIN.String())

func resetTestState() {
	testing.SetRealm(testing.NewCodeRealm(proxyPath))

	kvStore = store.NewKVStore(chain.PackageAddress(proxyPath))
	versionManager = version_manager.NewVersionManager(proxyPath, kvStore, initializeDomainStore)
	implementation = nil
}

// registerVersion registers pkgPath.
func registerVersion(cur realm, pkgPath string) {
	testing.SetRealm(testing.NewCodeRealm(pkgPath))
	RegisterInitializer(cross(cur), func(_ int, rlm realm, _ plimit.ILimitOrderStore) plimit.ILimitOrder {
		return &stubLimitOrder{}
	})
}

// Rejected upgrades must leave the active version unchanged.
func TestUpgradeImplRejected(cur realm, t *testing.T) {
	tests := []struct {
		name                 string
		caller               address
		expectedAbortMessage string
	}{
		{
			name:                 "non-admin caller",
			caller:               chain.PackageAddress("gno.land/r/gnoswap/other"),
			expectedAbortMessage: "unauthorized",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState()
			registerVersion(cur, implV0)
			registerVersion(cur, implV1)

			testing.SetRealm(testing.NewUserRealm(tt.caller))
			uassert.AbortsContains(t, cur, tt.expectedAbortMessage, func() {
				UpgradeImpl(cross(cur), implV1)
			})

			uassert.Equal(t, implV0, GetImplementationPackagePath())
		})
	}
}

func TestUpgradeImplRetainsPendingOrderState(cur realm, t *testing.T) {
	resetTestState()
	registerVersion(cur, implV0)
	registerVersion(cur, implV1)

	orderStore := NewLimitOrderStore(kvStore)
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

	testing.SetRealm(testing.NewCodeRealm(proxyPath))
	urequire.NoError(t, orderStore.SetOrders(0, cur, orders))
	urequire.NoError(t, orderStore.SetOrdersByOwner(0, cur, ordersByOwner))
	urequire.NoError(t, orderStore.SetPendingExecutionFees(0, cur, pendingExecutionFees))
	urequire.NoError(t, orderStore.SetNextOrderID(0, cur, 9))
	urequire.NoError(t, orderStore.SetConfig(0, cur, config))

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	UpgradeImpl(cross(cur), implV1)

	uassert.Equal(t, implV1, GetImplementationPackagePath())

	storedOrder, ok := orderStore.GetOrders().Get(plimit.OrderKey(7)).(*plimit.Order)
	if !ok || storedOrder.ID() != 7 || storedOrder.MakingAmount() != 20 {
		t.Fatalf("pending order was not retained after implementation upgrade")
	}

	ownerID, ok := orderStore.GetOrdersByOwner().Get(plimit.OwnerOrderKey(owner, 7)).(uint64)
	if !ok || ownerID != 7 {
		t.Fatalf("owner index = %v, want order ID 7", ownerID)
	}

	executionFeeAmount, ok := orderStore.GetPendingExecutionFees().Get("out").(int64)
	if !ok || executionFeeAmount != 29 {
		t.Fatalf("pending execution fee = %d, want 29", executionFeeAmount)
	}

	config = orderStore.GetConfig()
	if orderStore.GetNextOrderID() != 9 || config.ExecutionFeeRate() != 17 {
		t.Fatalf("next ID/config not retained after upgrade: got (%d, %d), want (9, 17)", orderStore.GetNextOrderID(), config.ExecutionFeeRate())
	}
}

func TestRegisterInitializerRejectsNilWithoutReservingVersion(cur realm, t *testing.T) {
	for _, tt := range []struct {
		name            string
		existingVersion string
		candidate       string
	}{
		{name: "first version", candidate: implV0},
		{name: "later version", existingVersion: implV0, candidate: implV1},
	} {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState()

			if tt.existingVersion != "" {
				registerVersion(cur, tt.existingVersion)
			}

			testing.SetRealm(testing.NewCodeRealm(tt.candidate))

			abort := revive(func() {
				RegisterInitializer(cross(cur), nil)
			})
			urequire.NotNil(t, abort)
			uassert.Equal(t, tt.existingVersion, GetImplementationPackagePath())

			registerVersion(cur, tt.candidate)

			testing.SetRealm(testing.NewUserRealm(adminAddr))
			UpgradeImpl(cross(cur), tt.candidate)
			uassert.Equal(t, tt.candidate, GetImplementationPackagePath())
		})
	}
}

func TestRegisterInitializerRejectsUntrustedCallers(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		callerPath    string
		userCaller    bool
		expectedAbort string
	}{
		{
			name:          "package outside implementation namespace",
			callerPath:    "gno.land/r/gnoswap/other",
			expectedAbort: "version_manager: caller is not in the domain path",
		},
		{
			name:          "package colliding with namespace prefix",
			callerPath:    proxyPath + "x",
			expectedAbort: "version_manager: caller is not in the domain path",
		},
		{
			name:          "user caller",
			userCaller:    true,
			expectedAbort: "version_manager: caller cannot be user",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState()
			registerVersion(cur, implV0)

			if tt.userCaller {
				testing.SetRealm(testing.NewUserRealm(registrationTestUser))
			} else {
				testing.SetRealm(testing.NewCodeRealm(tt.callerPath))
			}

			uassert.AbortsContains(t, cur, tt.expectedAbort, func() {
				RegisterInitializer(cross(cur), func(_ int, rlm realm, _ plimit.ILimitOrderStore) plimit.ILimitOrder {
					return &stubLimitOrder{}
				})
			})

			uassert.Equal(t, implV0, GetImplementationPackagePath())
		})
	}
}

func TestRegisteredLimitInitializerChecksContextAndStore(cur realm, t *testing.T) {
	for _, tt := range []struct {
		name     string
		stale    bool
		store    any
		expected string
	}{
		{name: "stale realm", stale: true, expected: "rlm does not match the current crossing frame"},
		{name: "wrong store type", store: "not a store", expected: "domainStore is not an ILimitOrderStore"},
		{name: "nil store", expected: "domainStore is not an ILimitOrderStore"},
	} {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState()
			registerVersion(cur, implV0)
			initializer := versionManager.GetInitializers()[implV0]

			uassert.AbortsContains(t, cur, tt.expected, func() {
				if tt.stale {
					invokeStaleLimitInitializer(cross(cur), cur, initializer, NewLimitOrderStore(kvStore))
					return
				}

				invokeCurrentLimitInitializer(cross(cur), initializer, tt.store)
			})
			uassert.Equal(t, implV0, GetImplementationPackagePath())
		})
	}
}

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

func TestTargetedCleanupCapabilityIsOptionalForLegacyImplementations(cur realm, t *testing.T) {
	resetTestState()
	registerVersion(cur, implV0)

	testing.SetRealm(testing.NewUserRealm(adminAddr))

	expired, cursor := CleanupExpiredOrders(cross(cur), 0, 1)
	uassert.Equal(t, 0, expired)
	uassert.Equal(t, uint64(0), cursor)

	uassert.AbortsContains(t, cur, errImplDoesNotSupportTargetedCleanup, func() {
		CleanupExpiredOrdersByIDs(cross(cur), "")
	})
}

func TestPendingFeeCollectionCapabilityIsOptionalForLegacyImplementations(cur realm, t *testing.T) {
	resetTestState()
	registerVersion(cur, implV0)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsContains(t, cur, errImplDoesNotSupportFeeCollection, func() {
		CollectPendingExecutionFee(cross(cur), "gno.land/r/onbloc/bar.BAR")
	})
}

// stubLimitOrder satisfies plimit.ILimitOrder so a version can be registered;
// the tests never call it.
type stubLimitOrder struct{}

func (*stubLimitOrder) CreateOrder(_ int, rlm realm, tokenIn, tokenOut string, makingAmount, takingAmount, slippageBps, expiresAt int64, baseToken string) uint64 {
	return 0
}

func (*stubLimitOrder) CancelOrder(_ int, rlm realm, orderID uint64) int64 { return 0 }

func (*stubLimitOrder) ExecuteOrder(_ int, rlm realm, orderID uint64, maxAmountIn int64, poolFee uint32, sqrtPriceLimitX96 string) (int64, int64) {
	panic("upgrade registration stub must not execute orders")
}

func (*stubLimitOrder) CleanupExpiredOrders(_ int, rlm realm, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	return 0, 0
}

func (*stubLimitOrder) SetExecutionFeeRate(_ int, rlm realm, executionFeeRate int64) {}

func (*stubLimitOrder) SetMaxSlippageBps(_ int, rlm realm, maxSlippageBps int64) {}

func (*stubLimitOrder) SetMinMakingAmount(_ int, rlm realm, minMakingAmount int64) {}

func (*stubLimitOrder) SetOrderDeadlines(_ int, rlm realm, minDuration, maxDuration int64) {}

func (*stubLimitOrder) SetMaxCleanupBatchSize(_ int, rlm realm, maxCleanupBatchSize int64) {}

func (*stubLimitOrder) GetOrder(orderID uint64) *plimit.Order { return nil }

func (*stubLimitOrder) GetConfig() *plimit.Config { return nil }

func (*stubLimitOrder) GetOrders() *rotree.ReadOnlyTree { return nil }

func (*stubLimitOrder) GetOrdersByOwner() *rotree.ReadOnlyTree { return nil }

func (*stubLimitOrder) GetPendingExecutionFeeAmount(tokenPath string) int64 { return 0 }

func (*stubLimitOrder) GetNextOrderID() uint64 { return 0 }

func (*stubLimitOrder) ExistsOrder(orderID uint64) bool { return false }

func (*stubLimitOrder) GetPendingExecutionFees() *rotree.ReadOnlyTree { return nil }
