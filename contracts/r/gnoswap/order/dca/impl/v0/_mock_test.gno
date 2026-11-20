package impl

import (
	"strings"
	"testing"
	"time"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	bptree "gno.land/p/nt/bptree/v0"

	_ "gno.land/r/gnoswap/common/v1" // activates common, used by the guards
	"gno.land/r/gnoswap/order/whitelist"
	"gno.land/r/gnoswap/pool"
)

// mockDCAOrderStore is an in-memory IDCAOrderStore without realm checks,
// for testing the implementation without the proxy realm.
type mockDCAOrderStore struct {
	orders          *bptree.BPTree
	ordersByOwner   *bptree.BPTree
	groups          *bptree.BPTree
	scheduledGroups *bptree.BPTree
	nextOrderID     uint64
	hasNextOrderID  bool
	config          *pdca.Config
	executing       bool
	ordersByGroup   *bptree.BPTree

	pendingExecutionFees *bptree.BPTree
	executionLogs        *bptree.BPTree
	orderAmountsByGroup  *bptree.BPTree
	tokenMinAmounts      *bptree.BPTree
	pairPriceLimits      *bptree.BPTree
}

func newMockDCAOrderStore() *mockDCAOrderStore {
	return &mockDCAOrderStore{}
}

func (s *mockDCAOrderStore) HasOrders() bool           { return s.orders != nil }
func (s *mockDCAOrderStore) GetOrders() *bptree.BPTree { return s.orders }
func (s *mockDCAOrderStore) HasOrdersByOwner() bool    { return s.ordersByOwner != nil }
func (s *mockDCAOrderStore) GetOrdersByOwner() *bptree.BPTree {
	return s.ordersByOwner
}
func (s *mockDCAOrderStore) HasGroups() bool           { return s.groups != nil }
func (s *mockDCAOrderStore) GetGroups() *bptree.BPTree { return s.groups }
func (s *mockDCAOrderStore) HasScheduledGroups() bool  { return s.scheduledGroups != nil }
func (s *mockDCAOrderStore) GetScheduledGroups() *bptree.BPTree {
	return s.scheduledGroups
}
func (s *mockDCAOrderStore) HasNextOrderID() bool    { return s.hasNextOrderID }
func (s *mockDCAOrderStore) GetNextOrderID() uint64  { return s.nextOrderID }
func (s *mockDCAOrderStore) HasConfig() bool         { return s.config != nil }
func (s *mockDCAOrderStore) GetConfig() *pdca.Config { return s.config }
func (s *mockDCAOrderStore) IsExecuting() bool       { return s.executing }

func (s *mockDCAOrderStore) SetOrders(_ int, _ realm, v *bptree.BPTree) error {
	s.orders = v
	return nil
}

func (s *mockDCAOrderStore) SetOrdersByOwner(_ int, _ realm, v *bptree.BPTree) error {
	s.ordersByOwner = v
	return nil
}

func (s *mockDCAOrderStore) SetGroups(_ int, _ realm, v *bptree.BPTree) error {
	s.groups = v
	return nil
}

func (s *mockDCAOrderStore) SetScheduledGroups(_ int, _ realm, v *bptree.BPTree) error {
	s.scheduledGroups = v
	return nil
}

func (s *mockDCAOrderStore) SetNextOrderID(_ int, _ realm, id uint64) error {
	s.nextOrderID = id
	s.hasNextOrderID = true

	return nil
}

func (s *mockDCAOrderStore) SetConfig(_ int, _ realm, config *pdca.Config) error {
	s.config = config
	return nil
}

func (s *mockDCAOrderStore) SetExecuting(_ int, _ realm, executing bool) error {
	s.executing = executing
	return nil
}

func (s *mockDCAOrderStore) HasOrdersByGroup() bool { return s.ordersByGroup != nil }
func (s *mockDCAOrderStore) GetOrdersByGroup() *bptree.BPTree {
	return s.ordersByGroup
}

func (s *mockDCAOrderStore) SetOrdersByGroup(_ int, _ realm, v *bptree.BPTree) error {
	s.ordersByGroup = v
	return nil
}

func (s *mockDCAOrderStore) HasPendingExecutionFees() bool { return s.pendingExecutionFees != nil }
func (s *mockDCAOrderStore) GetPendingExecutionFees() *bptree.BPTree {
	return s.pendingExecutionFees
}

func (s *mockDCAOrderStore) SetPendingExecutionFees(_ int, _ realm, v *bptree.BPTree) error {
	s.pendingExecutionFees = v
	return nil
}

func (s *mockDCAOrderStore) HasExecutionLogs() bool { return s.executionLogs != nil }
func (s *mockDCAOrderStore) GetExecutionLogs() *bptree.BPTree {
	return s.executionLogs
}

func (s *mockDCAOrderStore) SetExecutionLogs(_ int, _ realm, v *bptree.BPTree) error {
	s.executionLogs = v
	return nil
}

func (s *mockDCAOrderStore) HasOrderAmountsByGroup() bool { return s.orderAmountsByGroup != nil }
func (s *mockDCAOrderStore) GetOrderAmountsByGroup() *bptree.BPTree {
	return s.orderAmountsByGroup
}

func (s *mockDCAOrderStore) SetOrderAmountsByGroup(_ int, _ realm, v *bptree.BPTree) error {
	s.orderAmountsByGroup = v
	return nil
}

func (s *mockDCAOrderStore) HasTokenMinAmountsPerExecution() bool { return s.tokenMinAmounts != nil }
func (s *mockDCAOrderStore) GetTokenMinAmountsPerExecution() *bptree.BPTree {
	return s.tokenMinAmounts
}

func (s *mockDCAOrderStore) SetTokenMinAmountsPerExecution(_ int, _ realm, v *bptree.BPTree) error {
	s.tokenMinAmounts = v
	return nil
}

func (s *mockDCAOrderStore) HasPairPriceLimits() bool { return s.pairPriceLimits != nil }
func (s *mockDCAOrderStore) GetPairPriceLimits() *bptree.BPTree {
	return s.pairPriceLimits
}

func (s *mockDCAOrderStore) SetPairPriceLimits(_ int, _ realm, v *bptree.BPTree) error {
	s.pairPriceLimits = v
	return nil
}

// newTestDCAOrder returns an implementation over an initialized mock store
// and seeds the shared whitelist with the pools of ensureStack.
func newTestDCAOrder(cur realm) *dcaOrderImpl {
	for _, poolPath := range testStackPoolPaths() {
		if !pool.ExistsPoolPath(poolPath) {
			ensureStack(cur)
			break
		}
	}

	ensureDCAProtocolFeeRole(cur)

	d := newTestDCAOrderWithoutWhitelist(cur)
	d.store.GetConfig().SetMaxPoolPriceDeviationRate(0)
	// Tests skip time freely; limit ages are tested on their own.
	d.store.GetConfig().SetMaxPairPriceLimitAge(testUnboundedPriceLimitAge)

	for _, poolPath := range testStackPoolPaths() {
		whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, poolPath)
		setTestLoosePriceLimits(d.store.GetPairPriceLimits(), poolPath)
	}

	return d
}

// testUnboundedPriceLimitAge is a maximum pair price limit age no test
// reaches, for tests that are not about stale limits.
const testUnboundedPriceLimitAge int64 = 1 << 62

// testLoosePriceLimit returns a price limit of one 2^-128 output unit per
// input unit, which converts to the pool's extreme price: rounds sell their
// whole input, as without a limit.
func testLoosePriceLimit() *pdca.PairPriceLimit {
	return pdca.NewPairPriceLimit(u256.One(), time.Now().Unix())
}

// setTestLoosePriceLimits sets testLoosePriceLimit in both directions of the
// pair of poolPath ("token0:token1:fee").
func setTestLoosePriceLimits(pairPriceLimits *bptree.BPTree, poolPath string) {
	tokens := strings.Split(poolPath, ":")

	for _, key := range []string{pdca.PairKey(tokens[0], tokens[1]), pdca.PairKey(tokens[1], tokens[0])} {
		if !pairPriceLimits.Has(key) {
			pairPriceLimits.Set(key, testLoosePriceLimit())
		}
	}
}

// clearTestWhitelist removes every shared whitelist entry through its public
// admin API. Tests retain no mutable view of the shared tree.
func clearTestWhitelist(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))

	pools := whitelist.GetWhitelistedPools(whitelist.TargetDCA)
	for pools.Size() > 0 {
		poolPath, _ := pools.GetByIndex(0)
		whitelist.RemoveWhitelistedPool(cross(cur), whitelist.TargetDCA, poolPath)
	}
}

// setTestWhitelist replaces the shared whitelist through public admin calls.
func setTestWhitelist(cur realm, poolPaths ...string) {
	clearTestWhitelist(cur)
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))

	for _, poolPath := range poolPaths {
		whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, poolPath)
	}
}

// newTestDCAOrderWithoutWhitelist returns an implementation over an
// initialized mock store with an empty shared whitelist.
func newTestDCAOrderWithoutWhitelist(cur realm) *dcaOrderImpl {
	clearTestWhitelist(cur)

	s := newMockDCAOrderStore()
	if err := initStoreData(0, cur, s); err != nil {
		panic(err.Error())
	}

	return NewDCAOrderImpl(s).(*dcaOrderImpl)
}
