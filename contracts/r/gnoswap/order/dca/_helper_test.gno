package dca

import (
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	"gno.land/p/gnoswap/store/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/version_manager/v1"
	rotree "gno.land/p/nt/bptree/rotree/v0"
	bptree "gno.land/p/nt/bptree/v0"
	ufmt "gno.land/p/nt/ufmt/v0"
)

const testDomainPath = "gno.land/r/gnoswap/order/dca"

// resetTestState replaces the realm state with an empty store and
// version manager, as init does, and clears the implementation.
func resetTestState(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm(testDomainPath))

	kvStore = store.NewKVStore(cur.Address())
	versionManager = version_manager.NewVersionManager(testDomainPath, kvStore, initializeDomainStore)
	implementation = nil
}

// registerMock registers a mock implementation from the version package
// testDomainPath + "/" + version.
func registerMock(cur realm, version string) {
	testing.SetRealm(testing.NewCodeRealm(testDomainPath + "/" + version))
	RegisterInitializer(cross(cur), makeMockInitializer(version))
}

// makeMockInitializer returns an initializer of a mock implementation
// that records the store it was given.
func makeMockInitializer(version string) func(_ int, rlm realm, s pdca.IDCAOrderStore) pdca.IDCAOrder {
	return func(_ int, rlm realm, s pdca.IDCAOrderStore) pdca.IDCAOrder {
		return &mockDCAOrder{version: version, store: s}
	}
}

// registerRawInitializer registers initializer on the version manager
// directly, bypassing RegisterInitializer and its IDCAOrder typing.
func registerRawInitializer(cur realm, initializer func(_ int, rlm realm, s any) any) error {
	return versionManager.RegisterInitializer(0, cur, initializer)
}

// invokeInitializer calls a registered initializer with rlm.
func invokeInitializer(cur realm, rlm realm, initializer func(_ int, rlm realm, s any) any, s any) any {
	return initializer(0, rlm, s)
}

// mockImplementation returns the active implementation as a mock.
func mockImplementation() *mockDCAOrder {
	return implementation.(*mockDCAOrder)
}

// mockDCAOrder records the last call it received, formatted as
// "Name(args)", and returns fixed results.
type mockDCAOrder struct {
	version  string
	store    pdca.IDCAOrderStore
	lastCall string
}

func (m *mockDCAOrder) record(format string, args ...any) {
	m.lastCall = ufmt.Sprintf(format, args...)
}

func (m *mockDCAOrder) CreateOrder(
	_ int,
	rlm realm,
	inputToken string,
	outputToken string,
	interval int64,
	slotOffset int64,
	amountPerExecution int64,
	executionCount int64,
) uint64 {
	m.record("CreateOrder(%s,%s,%d,%d,%d,%d)", inputToken, outputToken, interval, slotOffset, amountPerExecution, executionCount)
	return 11
}

func (m *mockDCAOrder) CancelOrder(_ int, rlm realm, orderID uint64) (int64, int64) {
	m.record("CancelOrder(%d)", orderID)
	return 12, 13
}

func (m *mockDCAOrder) Claim(_ int, rlm realm, orderID uint64) int64 {
	m.record("Claim(%d)", orderID)
	return 14
}

func (m *mockDCAOrder) ExecuteGroup(_ int, rlm realm, groupID string, expectedAmountIn int64, amountOutMin int64, minOrderAmountOut int64) (int64, int64) {
	m.record("ExecuteGroup(%s,%d,%d,%d)", groupID, expectedAmountIn, amountOutMin, minOrderAmountOut)
	return 15, 16
}

func (m *mockDCAOrder) ClaimGroupOrders(_ int, rlm realm, groupID string, startAfterOrderID uint64, maxOrderCount int) (int, uint64) {
	m.record("ClaimGroupOrders(%s,%d,%d)", groupID, startAfterOrderID, maxOrderCount)
	return 17, 18
}

func (m *mockDCAOrder) SetExecutionFeeRate(_ int, rlm realm, executionFeeRate int64) {
	m.record("SetExecutionFeeRate(%d)", executionFeeRate)
}

func (m *mockDCAOrder) SetSlotStep(_ int, rlm realm, interval int64, slotStep int64) {
	m.record("SetSlotStep(%d,%d)", interval, slotStep)
}

func (m *mockDCAOrder) AddAllowedInterval(_ int, rlm realm, interval int64) {
	m.record("AddAllowedInterval(%d)", interval)
}

func (m *mockDCAOrder) RemoveAllowedInterval(_ int, rlm realm, interval int64) {
	m.record("RemoveAllowedInterval(%d)", interval)
}

func (m *mockDCAOrder) SetOrderLimits(_ int, rlm realm, minAmountPerExecution int64, maxExecutionCount int64) {
	m.record("SetOrderLimits(%d,%d)", minAmountPerExecution, maxExecutionCount)
}

func (m *mockDCAOrder) SetMaxPoolPriceDeviationRate(_ int, rlm realm, maxPoolPriceDeviationRate int64) {
	m.record("SetMaxPoolPriceDeviationRate(%d)", maxPoolPriceDeviationRate)
}

func (m *mockDCAOrder) SetMinExecutionGapRate(_ int, rlm realm, minExecutionGapRate int64) {
	m.record("SetMinExecutionGapRate(%d)", minExecutionGapRate)
}

func (m *mockDCAOrder) SetMaxClaimBatchSize(_ int, rlm realm, maxClaimBatchSize int64) {
	m.record("SetMaxClaimBatchSize(%d)", maxClaimBatchSize)
}

func (m *mockDCAOrder) AddWhitelistedPool(_ int, rlm realm, poolPath string) {
	m.record("AddWhitelistedPool(%s)", poolPath)
}

func (m *mockDCAOrder) RemoveWhitelistedPool(_ int, rlm realm, poolPath string) {
	m.record("RemoveWhitelistedPool(%s)", poolPath)
}

func (m *mockDCAOrder) ForceCancelOrder(_ int, rlm realm, orderID uint64) (int64, int64) {
	m.record("ForceCancelOrder(%d)", orderID)
	return 21, 22
}

func (m *mockDCAOrder) CollectPendingExecutionFee(_ int, rlm realm, tokenPath string) (int64, int64) {
	m.record("CollectPendingExecutionFee(%s)", tokenPath)
	return 23, 24
}

func (m *mockDCAOrder) SetTokenMinAmountPerExecution(_ int, rlm realm, tokenPath string, minAmountPerExecution int64) {
	m.record("SetTokenMinAmountPerExecution(%s,%d)", tokenPath, minAmountPerExecution)
}

func (m *mockDCAOrder) SetPairPriceLimit(_ int, rlm realm, inputToken string, outputToken string, minOutputPerInputX128 string) {
	m.record("SetPairPriceLimit(%s,%s,%s)", inputToken, outputToken, minOutputPerInputX128)
}

func (m *mockDCAOrder) GetTokenMinAmountPerExecution(tokenPath string) int64 {
	m.record("GetTokenMinAmountPerExecution(%s)", tokenPath)
	return 23
}

func (m *mockDCAOrder) GetMinAmountPerExecution(tokenPath string) int64 {
	m.record("GetMinAmountPerExecution(%s)", tokenPath)
	return 24
}

func (m *mockDCAOrder) GetTokenMinAmountsPerExecution() *rotree.ReadOnlyTree {
	m.record("GetTokenMinAmountsPerExecution()")
	return mockTree(10)
}

func (m *mockDCAOrder) GetPairPriceLimit(inputToken string, outputToken string) (*pdca.PairPriceLimit, bool) {
	m.record("GetPairPriceLimit(%s,%s)", inputToken, outputToken)

	if inputToken == "missing" {
		return nil, false
	}

	return pdca.NewPairPriceLimit(u256.NewUint(25), 26), true
}

func (m *mockDCAOrder) GetPairPriceLimits() *rotree.ReadOnlyTree {
	m.record("GetPairPriceLimits()")
	return mockTree(11)
}

func (m *mockDCAOrder) GetOrder(orderID uint64) (*pdca.Order, error) {
	m.record("GetOrder(%d)", orderID)
	return nil, ufmt.Errorf("order %d", orderID)
}

func (m *mockDCAOrder) GetGroup(groupID string) (*pdca.Group, error) {
	m.record("GetGroup(%s)", groupID)
	return nil, ufmt.Errorf("group %s", groupID)
}

func (m *mockDCAOrder) GetConfig() *pdca.Config {
	m.record("GetConfig()")
	return pdca.NewConfig(3, 30, []int64{60})
}

func (m *mockDCAOrder) GetClaimableAmount(orderID uint64) int64 {
	m.record("GetClaimableAmount(%d)", orderID)
	return 19
}

func (m *mockDCAOrder) GetNextOrderID() uint64 {
	m.record("GetNextOrderID()")
	return 21
}

func (m *mockDCAOrder) ExistsOrder(orderID uint64) bool {
	m.record("ExistsOrder(%d)", orderID)
	return true
}

func (m *mockDCAOrder) GetOrders() *rotree.ReadOnlyTree {
	m.record("GetOrders()")
	return mockTree(1)
}

func (m *mockDCAOrder) GetOrdersByOwner() *rotree.ReadOnlyTree {
	m.record("GetOrdersByOwner()")
	return mockTree(2)
}

func (m *mockDCAOrder) GetExecutionLogs() *rotree.ReadOnlyTree {
	m.record("GetExecutionLogs()")
	return mockTree(3)
}

func (m *mockDCAOrder) ExistsGroup(groupID string) bool {
	m.record("ExistsGroup(%s)", groupID)
	return true
}

func (m *mockDCAOrder) GetGroups() *rotree.ReadOnlyTree {
	m.record("GetGroups()")
	return mockTree(4)
}

func (m *mockDCAOrder) GetGroupRoundMarks(groupID string) *rotree.ReadOnlyTree {
	m.record("GetGroupRoundMarks(%s)", groupID)
	return mockTree(5)
}

func (m *mockDCAOrder) GetOrdersByGroup() *rotree.ReadOnlyTree {
	m.record("GetOrdersByGroup()")
	return mockTree(6)
}

func (m *mockDCAOrder) GetOrderAmountsByGroup() *rotree.ReadOnlyTree {
	m.record("GetOrderAmountsByGroup()")
	return mockTree(10)
}

func (m *mockDCAOrder) GetScheduledGroups() *rotree.ReadOnlyTree {
	m.record("GetScheduledGroups()")
	return mockTree(7)
}

func (m *mockDCAOrder) GetPendingExecutionFees() *rotree.ReadOnlyTree {
	m.record("GetPendingExecutionFees()")
	return mockTree(8)
}

func (m *mockDCAOrder) GetExecutableGroups(cursor string, count int) ([]*pdca.Group, error) {
	m.record("GetExecutableGroups(%s,%d)", cursor, count)
	return []*pdca.Group{}, nil
}

func (m *mockDCAOrder) GetOrderIDsByOwner(owner address, startAfterID uint64, count int) []uint64 {
	m.record("GetOrderIDsByOwner(%s,%d,%d)", owner.String(), startAfterID, count)
	return []uint64{1, 2}
}

func (m *mockDCAOrder) GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) []uint64 {
	m.record("GetOrderIDsByGroup(%s,%d,%d)", groupID, startAfterID, count)
	return []uint64{3}
}

func (m *mockDCAOrder) GetOrderExecutionLogs(orderID uint64, count int) ([]*pdca.ExecutionLog, error) {
	m.record("GetOrderExecutionLogs(%d,%d)", orderID, count)
	return []*pdca.ExecutionLog{}, nil
}

func (m *mockDCAOrder) GetPendingExecutionFeeAmount(tokenPath string) int64 {
	m.record("GetPendingExecutionFeeAmount(%s)", tokenPath)
	return 20
}

func (m *mockDCAOrder) GetExecutionQuote(groupID string) string {
	m.record("GetExecutionQuote(%s)", groupID)
	return "quote"
}

func (m *mockDCAOrder) IsWhitelistedPool(poolPath string) bool {
	m.record("IsWhitelistedPool(%s)", poolPath)
	return true
}

func (m *mockDCAOrder) GetWhitelistedPools() *rotree.ReadOnlyTree {
	m.record("GetWhitelistedPools()")
	return mockTree(9)
}

// mockTree returns a read-only view of a tree with size entries,
// so proxy tests can tell the forwarded trees apart by Size.
func mockTree(size int) *rotree.ReadOnlyTree {
	tree := bptree.NewBPTreeN(16)
	for i := 0; i < size; i++ {
		tree.Set(ufmt.Sprintf("%02d", i), i)
	}

	return rotree.Wrap(tree, nil)
}
