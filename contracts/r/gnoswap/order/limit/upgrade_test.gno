package limit

import (
	"chain"
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/p/gnoswap/store/v1"
	"gno.land/p/gnoswap/version_manager/v1"
	uassert "gno.land/p/nt/uassert/v0"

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

// registerVersion registers pkgPath; setExecuting simulates that version
// being inside an order swap when it is activated.
func registerVersion(cur realm, pkgPath string, setExecuting bool) {
	testing.SetRealm(testing.NewCodeRealm(pkgPath))
	RegisterInitializer(cross(cur), func(_ int, rlm realm, s plimit.ILimitOrderStore) plimit.ILimitOrder {
		if setExecuting {
			if err := s.SetExecuting(0, rlm, true); err != nil {
				panic(err.Error())
			}
		}
		return &stubLimitOrder{}
	})
}

// Rejected upgrades must leave the active version unchanged.
func TestUpgradeImplRejected(cur realm, t *testing.T) {
	tests := []struct {
		name                 string
		executing            bool
		caller               address
		expectedAbortMessage string
	}{
		{
			name:                 "non-admin caller",
			caller:               chain.PackageAddress("gno.land/r/gnoswap/other"),
			expectedAbortMessage: "unauthorized",
		},
		{
			name:                 "admin during an order execution",
			executing:            true,
			caller:               adminAddr,
			expectedAbortMessage: ErrUpgradeWhileExecuting,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState()
			registerVersion(cur, implV0, tt.executing)
			registerVersion(cur, implV1, false)

			testing.SetRealm(testing.NewUserRealm(tt.caller))
			uassert.AbortsContains(t, cur, tt.expectedAbortMessage, func() {
				UpgradeImpl(cross(cur), implV1)
			})

			uassert.Equal(t, implV0, GetImplementationPackagePath())
		})
	}
}

// stubLimitOrder satisfies plimit.ILimitOrder so a version can be registered;
// the tests never call it.
type stubLimitOrder struct{}

func (*stubLimitOrder) CreateOrder(_ int, rlm realm, poolPath, tokenIn, tokenOut string, amountIn, minAmountOut, slippageBps, expiredAt int64) uint64 {
	return 0
}

func (*stubLimitOrder) CancelOrder(_ int, rlm realm, orderID uint64) int64 { return 0 }

func (*stubLimitOrder) ExecuteOrder(_ int, rlm realm, orderID uint64, amountIn int64) (int64, int64) {
	return 0, 0
}

func (*stubLimitOrder) CleanupExpiredOrders(_ int, rlm realm, startAfterOrderID uint64, maxOrders int) (int, uint64) {
	return 0, 0
}

func (*stubLimitOrder) SetExecutionFeeBps(_ int, rlm realm, feeBps int64) {}

func (*stubLimitOrder) SetOrderDeadlines(_ int, rlm realm, minDuration, maxDuration int64) {}

func (*stubLimitOrder) SetMaxCleanupBatch(_ int, rlm realm, maxOrders int64) {}

func (*stubLimitOrder) GetOrderJSON(orderID uint64) string { return "" }

func (*stubLimitOrder) GetConfigJSON() string { return "" }

func (*stubLimitOrder) GetOrderIDs(startAfterID uint64, count int) string { return "" }

func (*stubLimitOrder) GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string {
	return ""
}

func (*stubLimitOrder) GetExecutionQuote(orderID uint64, amountIn int64) string { return "" }
