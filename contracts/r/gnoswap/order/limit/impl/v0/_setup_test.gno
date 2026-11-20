package impl

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	store "gno.land/p/gnoswap/store/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/order/whitelist"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	"gno.land/r/gnoswap/position"
	_ "gno.land/r/gnoswap/position/v1"
	rbac "gno.land/r/gnoswap/rbac/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	unitFooPath          = "gno.land/r/onbloc/foo.FOO"
	unitBarPath          = "gno.land/r/onbloc/bar.BAR"
	unitMaxApprove int64 = 9223372036854775806
)

var (
	unitAdmin        = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	unitKeeper       = testutils.TestAddress("limit-unit-keeper")
	unitAlice        = testutils.TestAddress("limit-unit-alice")
	unitBob          = testutils.TestAddress("limit-unit-bob")
	unitLastPoolTime int64
)

// Like DCA's ensureStack, retain the real pool but advance the reset test clock
// past its last observation. Calls use the public proxy so custody matches the
// address checked by Limit's balance-delta reconciliation.
func unitPrepare(cur realm) {
	if now := time.Now().Unix(); now <= unitLastPoolTime {
		testing.SkipHeights((unitLastPoolTime-now)/5 + 1)
	}

	testing.SetRealm(testing.NewUserRealm(unitAdmin))

	if roleAddress, err := rbac.GetRoleAddress("order_limit"); err == nil {
		if roleAddress != lo.Address() {
			panic("order_limit role is not registered to the Limit proxy")
		}
	} else {
		rbac.RegisterRole(cross(cur), "order_limit", lo.Address())
	}

	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, unitKeeper)

	poolPath := pool.GetPoolPath(unitBarPath, unitFooPath, 500)
	if !pool.ExistsPoolPath(poolPath) {
		poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
		gns.Approve(cross(cur), poolAddress, pool.GetPoolCreationFee())
		pool.CreatePool(cross(cur), unitBarPath, unitFooPath, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
		foo.Approve(cross(cur), poolAddress, unitMaxApprove)
		bar.Approve(cross(cur), poolAddress, unitMaxApprove)
		position.Mint(cross(cur), unitBarPath, unitFooPath, 500, -10000, 10000,
			"100000000", "100000000", "0", "0", time.Now().Unix()+3600, unitAdmin, "")
		unitLastPoolTime = time.Now().Unix()
	}

	if !whitelist.IsWhitelistedPool(whitelist.TargetLimit, poolPath) {
		whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetLimit, poolPath)
	}
}

func unitCreate(cur realm, owner address, making, taking, expiresAt int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Transfer(cross(cur), owner, making)
	testing.SetRealm(testing.NewUserRealm(owner))
	foo.Approve(cross(cur), lo.Address(), unitMaxApprove)

	return lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, making, taking, 0, expiresAt, unitFooPath)
}

func unitExecute(cur realm, orderID uint64, amount int64) (int64, int64) {
	testing.SetRealm(testing.NewUserRealm(unitKeeper))

	actualInput, output := lo.ExecuteOrder(cross(cur), orderID, amount, 500, "0")
	unitLastPoolTime = time.Now().Unix()

	return actualInput, output
}

const initTestTokenPath = "gno.land/r/onbloc/foo.FOO"

func newInitializedLimitOrderStore(cur realm) plimit.ILimitOrderStore {
	orderStore := lo.NewLimitOrderStore(store.NewKVStore(cur.Address()))
	if err := initStoreData(0, cur, orderStore); err != nil {
		panic(err.Error())
	}

	return orderStore
}

// Crossing helpers mirror the proxy so testing.SetRealm is visible as Previous.
func setTestExecutionFeeRate(cur realm, implementation plimit.ILimitOrder, executionFeeRate int64) {
	implementation.SetExecutionFeeRate(0, cur, executionFeeRate)
}

func setTestMaxSlippageBps(cur realm, implementation plimit.ILimitOrder, maxSlippageBps int64) {
	implementation.SetMaxSlippageBps(0, cur, maxSlippageBps)
}

func setTestMinMakingAmount(cur realm, implementation plimit.ILimitOrder, minMakingAmount int64) {
	implementation.SetMinMakingAmount(0, cur, minMakingAmount)
}

func setTestOrderDeadlines(cur realm, implementation plimit.ILimitOrder, minDuration, maxDuration int64) {
	implementation.SetOrderDeadlines(0, cur, minDuration, maxDuration)
}

func setTestMaxCleanupBatchSize(cur realm, implementation plimit.ILimitOrder, maxCleanupBatchSize int64) {
	implementation.SetMaxCleanupBatchSize(0, cur, maxCleanupBatchSize)
}

func cleanupTestOrders(cur realm, implementation plimit.ILimitOrder, startAfter uint64, maxOrders int) (int, uint64) {
	return implementation.CleanupExpiredOrders(0, cur, startAfter, maxOrders)
}

func cancelTestOrder(cur realm, implementation plimit.ILimitOrder, orderID uint64) int64 {
	return implementation.CancelOrder(0, cur, orderID)
}

func executeTestOrder(cur realm, implementation plimit.ILimitOrder, orderID uint64, maxAmountIn int64, poolFee uint32, sqrtPriceLimitX96 string) (int64, int64) {
	return implementation.ExecuteOrder(0, cur, orderID, maxAmountIn, poolFee, sqrtPriceLimitX96)
}

func createTestOrder(cur realm, implementation plimit.ILimitOrder, tokenIn, tokenOut string, making, taking, slippage, expiresAt int64) uint64 {
	baseToken := tokenIn
	if baseToken == "" {
		baseToken = tokenOut
	}

	return implementation.CreateOrder(0, cur, tokenIn, tokenOut, making, taking, slippage, expiresAt, baseToken)
}
