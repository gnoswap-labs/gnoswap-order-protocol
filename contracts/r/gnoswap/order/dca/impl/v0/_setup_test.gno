package impl

import (
	"chain"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	"gno.land/p/gnoswap/order/access/manager/v0"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
	bptree "gno.land/p/nt/bptree/v0"
	testutils "gno.land/p/nt/testutils/v0"

	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	rbac "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/halt/v1"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/baz"
	"gno.land/r/onbloc/foo"
)

// The GnoSwap stack used by entry-point tests: pools at tick 0, see ensureStack.
// Calls into the implementation go through the dca proxy (see callAs), so
// rlm.Previous() is the user set by callAs and the escrow is testEscrowAddr,
// the proxy's address, as in production.

const (
	testFee10000   uint32 = 10000
	testFee500     uint32 = 500
	testFee3000    uint32 = 3000
	testMaxApprove int64  = 9223372036854775806
	testBazPath           = "gno.land/r/onbloc/baz.BAZ" // pooled with BAR only
)

var (
	testEscrowPath         = "gno.land/r/gnoswap/order/dca"
	testEscrowAddr         = chain.PackageAddress(testEscrowPath)
	testAdminAddr, _       = access.GetAddress(prbac.ROLE_ADMIN.String())
	testPoolAddr, _        = access.GetAddress(prbac.ROLE_POOL.String())
	testProtocolFeeAddr, _ = access.GetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	testAliceAddr          = testutils.TestAddress("alice")
	testBobAddr            = testutils.TestAddress("bob")
	testKeeperAddr         = testutils.TestAddress("keeper")
	testLPAddr             = testutils.TestAddress("lp")
)

// testLastTimestamp is the latest block time a pool was touched at.
// Pools outlive a test function but block time restarts with each one,
// and a pool rejects an observation older than its last.
var testLastTimestamp int64

// syncClock skips blocks past testLastTimestamp.
func syncClock() {
	now := time.Now().Unix()
	if now <= testLastTimestamp {
		testing.SkipHeights((testLastTimestamp-now)/5 + 1)
	}
}

// markClock records the current block time as touching the pools.
func markClock() {
	if now := time.Now().Unix(); now > testLastTimestamp {
		testLastTimestamp = now
	}
}

// ensureStack creates the pools of the entry-point tests once:
// a thin 0.05% and a deep 0.3% BAR/FOO pool, so rounds pick the deep pool
// by output, and a single 0.05% BAR/BAZ pool.
func ensureStack(cur realm) {
	syncClock()
	ensureDCAProtocolFeeRole(cur)
	ensurePublicRounds(cur)
	ensurePool(cur, testBarPath, testFooPath, testFee500, "100000")
	ensurePool(cur, testBarPath, testFooPath, testFee3000, "10000000")
	ensurePool(cur, testBarPath, testBazPath, testFee500, "1000000")
}

func ensureDCAProtocolFeeRole(cur realm) {
	if roleAddress, err := rbac.GetRoleAddress("order_dca"); err == nil {
		if roleAddress != dca.Address() {
			panic("order_dca role is not registered to the DCA proxy")
		}

		return
	}

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	rbac.RegisterRole(cross(cur), "order_dca", dca.Address())
}

// testStackPoolPaths returns the paths of the pools ensureStack creates.
func testStackPoolPaths() []string {
	return []string{
		pool.GetPoolPath(testBarPath, testFooPath, testFee500),
		pool.GetPoolPath(testBarPath, testFooPath, testFee3000),
		pool.GetPoolPath(testBarPath, testBazPath, testFee500),
	}
}

// newTestWhitelist returns a pool whitelist of poolPaths.
func newTestWhitelist(poolPaths ...string) *bptree.BPTree {
	whitelistedPools := bptree.NewBPTreeN(dcaBPTreeFanOut)
	for _, poolPath := range poolPaths {
		whitelistedPools.Set(poolPath, true)
	}

	return whitelistedPools
}

// ensurePublicRounds makes ExecuteGroup public on the proxy path, which the
// keeper check sees; deployment restricts it to DCAKeeperRole.
func ensurePublicRounds(cur realm) {
	if keeper.GetTargetFunctionRole(testEscrowPath, keeper.SelectorExecuteGroup) == manager.PublicRole {
		return
	}

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorExecuteGroup, manager.PublicRole)
}

// ensurePool creates the token0/token1 pool of fee at tick 0 with liquidity
// on ticks [-12000, 12000] unless it exists, and returns its path.
// token0 must sort before token1.
func ensurePool(cur realm, token0 string, token1 string, fee uint32, liquidity string) string {
	poolPath := pool.GetPoolPath(token0, token1, fee)
	if pool.ExistsPoolPath(poolPath) {
		return poolPath
	}

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	gns.Approve(cross(cur), testPoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), token0, token1, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	transferToken(cur, token0, testLPAddr, 50_000_000)
	transferToken(cur, token1, testLPAddr, 50_000_000)

	testing.SetRealm(testing.NewUserRealm(testLPAddr))
	approveToken(cur, token0, testPoolAddr)
	approveToken(cur, token1, testPoolAddr)
	position.Mint(
		cross(cur),
		token0,
		token1,
		fee,
		-12000,
		12000,
		liquidity,
		liquidity,
		"0",
		"0",
		time.Now().Unix()+3600,
		testLPAddr,
		"",
	)
	markClock()

	return poolPath
}

// ensureOutOfRangePool creates the token0/token1 pool of fee at tick 0 with
// liquidity only on ticks [tickLower, tickUpper] above it, unless it exists,
// and returns its path: the pool has no active liquidity at its price.
func ensureOutOfRangePool(cur realm, token0 string, token1 string, fee uint32, tickLower int32, tickUpper int32, amount string) string {
	poolPath := pool.GetPoolPath(token0, token1, fee)
	if pool.ExistsPoolPath(poolPath) {
		return poolPath
	}

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	gns.Approve(cross(cur), testPoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), token0, token1, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	transferToken(cur, token0, testLPAddr, 50_000_000)
	transferToken(cur, token1, testLPAddr, 50_000_000)

	testing.SetRealm(testing.NewUserRealm(testLPAddr))
	approveToken(cur, token0, testPoolAddr)
	approveToken(cur, token1, testPoolAddr)
	position.Mint(
		cross(cur),
		token0,
		token1,
		fee,
		tickLower,
		tickUpper,
		amount,
		amount,
		"0",
		"0",
		time.Now().Unix()+3600,
		testLPAddr,
		"",
	)
	markClock()

	return poolPath
}

// testPriceLimitFromPool returns the price limit toleranceBps below the
// current pool rate of selling inputToken for outputToken on poolPath,
// before the pool fee; a negative toleranceBps sets it above the rate.
func testPriceLimitFromPool(poolPath string, inputToken string, outputToken string, toleranceBps int64) *pdca.PairPriceLimit {
	sqrtPrice, err := pool.GetSlot0SqrtPriceX96(poolPath)
	if err != nil {
		panic(err.Error())
	}

	sqrtPriceX96 := u256.MustFromDecimal(sqrtPrice)
	q64 := u256.One().Lsh(u256.One(), 64)
	q128 := u256.One().Lsh(u256.One(), 128)

	// token1 per token0, in Q128.
	rateX128 := u256.MulDiv(sqrtPriceX96, sqrtPriceX96, q64)

	zeroForOne, _, _ := swapDirection(inputToken, outputToken)
	if !zeroForOne {
		rateX128 = u256.MulDiv(q128, q128, rateX128)
	}

	limitX128 := u256.MulDiv(rateX128, u256.NewUint(uint64(10_000-toleranceBps)), u256.NewUint(10_000))

	return pdca.NewPairPriceLimit(limitX128, time.Now().Unix())
}

// testLooseSqrtPriceLimit returns the swap price limit of testLoosePriceLimit.
func testLooseSqrtPriceLimit(zeroForOne bool) string {
	return calculateSqrtPriceLimitX96(testLoosePriceLimit().MinOutputPerInputX128(), 0, zeroForOne).ToString()
}

// ensureEmptyPoolAtTick creates the token0/token1 pool of fee at tick without
// liquidity unless it exists, and returns its path.
func ensureEmptyPoolAtTick(cur realm, token0 string, token1 string, fee uint32, tick int32) string {
	poolPath := pool.GetPoolPath(token0, token1, fee)
	if pool.ExistsPoolPath(poolPath) {
		return poolPath
	}

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	gns.Approve(cross(cur), testPoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), token0, token1, fee, gnsmath.TickMathGetSqrtRatioAtTick(tick).ToString())
	markClock()

	return poolPath
}

// ensureEmptyPool creates the token0/token1 pool of fee at tick 0 without
// liquidity unless it exists, and returns its path.
func ensureEmptyPool(cur realm, token0 string, token1 string, fee uint32) string {
	poolPath := pool.GetPoolPath(token0, token1, fee)
	if pool.ExistsPoolPath(poolPath) {
		return poolPath
	}

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	gns.Approve(cross(cur), testPoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), token0, token1, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	markClock()

	return poolPath
}

// transferToken sends amount of a test token from the current realm.
func transferToken(cur realm, tokenPath string, to address, amount int64) {
	switch tokenPath {
	case testFooPath:
		foo.Transfer(cross(cur), to, amount)
	case testBarPath:
		bar.Transfer(cross(cur), to, amount)
	case testBazPath:
		baz.Transfer(cross(cur), to, amount)
	}
}

// approveToken lets spender move any amount of a test token.
func approveToken(cur realm, tokenPath string, spender address) {
	switch tokenPath {
	case testFooPath:
		foo.Approve(cross(cur), spender, testMaxApprove)
	case testBarPath:
		bar.Approve(cross(cur), spender, testMaxApprove)
	case testBazPath:
		baz.Approve(cross(cur), spender, testMaxApprove)
	}
}

// fund gives user amount FOO and approves the escrow for it.
func fund(cur realm, user address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	foo.Transfer(cross(cur), user, amount)

	testing.SetRealm(testing.NewUserRealm(user))
	foo.Approve(cross(cur), testEscrowAddr, testMaxApprove)
}

// callAs runs fn as a call from user through the dca proxy, as production
// calls are: fn receives the proxy's realm, so rlm.Previous() is user, the
// escrow is testEscrowAddr, and rounds pay their swaps through
// dca.NewSwapCallback. The implementation under test is still the one fn
// calls; the proxy only lends its realm (see proxyRouteImpl).
func callAs(cur realm, user address, fn func(_ int, rlm realm)) {
	ensureProxyRoute(cur)

	pendingProxyCall = fn
	defer func() { pendingProxyCall = nil }()

	testing.SetRealm(testing.NewUserRealm(user))
	dca.Claim(cross(cur), proxyRouteOrderID)
}

// proxyRoutePath is a test-only implementation version of the proxy. Its
// Claim of proxyRouteOrderID runs the pending callAs function with the
// proxy's realm; it implements nothing else. The function's implementation
// keeps its own mock store, so the route holds the proxy store's execution
// lock for the call: dca.NewSwapCallback pays only under that lock, which
// the dca package tests and the scenarios check against real rounds.
const (
	proxyRoutePath    = "gno.land/r/gnoswap/order/dca/impl/unittest"
	proxyRouteOrderID = ^uint64(0)
)

var (
	pendingProxyCall func(_ int, rlm realm)
	proxyRouteStore  pdca.IDCAOrderStore
)

type proxyRouteImpl struct {
	pdca.IDCAOrder // nil: only Claim is routed
}

func (*proxyRouteImpl) Claim(_ int, rlm realm, orderID uint64) int64 {
	if orderID != proxyRouteOrderID || pendingProxyCall == nil {
		panic("proxy route: no pending test call")
	}

	if err := proxyRouteStore.SetExecuting(0, rlm, true); err != nil {
		panic(err.Error())
	}

	pendingProxyCall(0, rlm)

	if err := proxyRouteStore.SetExecuting(0, rlm, false); err != nil {
		panic(err.Error())
	}

	return 0
}

// ensureProxyRoute registers proxyRouteImpl as the proxy's active
// implementation once.
func ensureProxyRoute(cur realm) {
	if dca.GetImplementationPackagePath() == proxyRoutePath {
		return
	}

	testing.SetRealm(testing.NewCodeRealm(proxyRoutePath))
	dca.RegisterInitializer(cross(cur), func(_ int, rlm realm, proxyStore pdca.IDCAOrderStore) pdca.IDCAOrder {
		proxyRouteStore = proxyStore

		return &proxyRouteImpl{}
	})

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	dca.UpgradeImpl(cross(cur), proxyRoutePath)
}

// setHalted halts or resumes protocol fee collection.
func setHalted(cur realm, halted bool) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	halt.SetOperationStatus(cross(cur), halt.OpTypeProtocolFee, halted)
}

// createFundedOrder funds owner and creates an order of the FOO->BAR minute
// group at slot 0, and returns its ID.
func createFundedOrder(cur realm, d *dcaOrderImpl, owner address, amountPerExecution int64, executionCount int64) uint64 {
	fund(cur, owner, amountPerExecution*executionCount)

	orderID := uint64(0)

	callAs(cur, owner, func(_ int, rlm realm) {
		orderID = d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, amountPerExecution, executionCount)
	})

	return orderID
}

// skipToDue skips blocks (5s each) until the group's next round is due,
// and at least one block: pools reject two swaps at the same time.
func skipToDue(d *dcaOrderImpl, groupID string) {
	syncClock()

	group, err := d.getGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	wait := group.NextExecutionTimestamp() - time.Now().Unix()
	if wait < 5 {
		wait = 5
	}

	testing.SkipHeights((wait + 4) / 5)
}

// executeDue waits for the group's next round and executes it as the keeper.
func executeDue(cur realm, d *dcaOrderImpl, groupID string) (int64, int64) {
	skipToDue(d, groupID)

	executedAmountIn, executedAmountOut := int64(0), int64(0)

	callAs(cur, testKeeperAddr, func(_ int, rlm realm) {
		executedAmountIn, executedAmountOut = d.ExecuteGroup(0, rlm, groupID, 0, 0, 0)
	})
	markClock()

	return executedAmountIn, executedAmountOut
}

// mustOrder returns a stored order.
func mustOrder(d *dcaOrderImpl, orderID uint64) *pdca.Order {
	order, err := d.getOrder(orderID)
	if err != nil {
		panic(err.Error())
	}

	return order
}

// mustGroup returns a stored group.
func mustGroup(d *dcaOrderImpl, groupID string) *pdca.Group {
	group, err := d.getGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	return group
}
