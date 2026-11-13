// PKGPATH: gno.land/r/demo/main

// DCA order - manager settings with the deployment roles: the pool manager
// role sets per-token minimum order sizes and pair price limits, the DCA keeper
// role runs rounds and force-cancels orders, and neither role can do the
// other's work.
//
// A round sells only within the pair price limit, whatever amountOutMin the
// keeper passes: a limit above the pool price makes the round revert, and a
// limit 5% under it lets the round run with a pool output of at least 95% of
// the input at a one-for-one price.

package main

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/order/access/manager/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	testutils "gno.land/p/nt/testutils/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	groupID = h.FooBar(h.Minute)

	alice        = h.User("alice")
	managerAddr  = testutils.TestAddress("manager")
	managerRealm = testing.NewUserRealm(managerAddr)
)

func main(cur realm) {
	setup(cur)
	checkDeploymentRoles()
	setTokenMinimum(cur)
	runWithinThePriceLimit(cur)
	forceCancelAnOrder(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	keeper.GrantRole(cross(cur), keeper.PoolManagerRole, managerAddr)
	dca.SetMaxPoolPriceDeviationRate(cross(cur), h.DefaultMaxPoolPriceDeviationRate)
	println()
}

func checkDeploymentRoles() {
	println("[SCENARIO] 1. Deployment assigns rounds and force cancellations to keepers, settings to managers")

	for _, selector := range []manager.Selector{keeper.SelectorExecuteGroup, keeper.SelectorForceCancelOrder} {
		h.Eq(keeper.DCAKeeperRole.Uint64(), keeper.GetTargetFunctionRole(keeper.DCATarget, selector).Uint64())
	}

	for _, selector := range []manager.Selector{
		keeper.SelectorSetTokenMinAmountPerExecution,
		keeper.SelectorSetPairPriceLimit,
	} {
		h.Eq(keeper.PoolManagerRole.Uint64(), keeper.GetTargetFunctionRole(keeper.DCATarget, selector).Uint64())
	}

	for _, selector := range []manager.Selector{keeper.SelectorAddWhitelistedPool, keeper.SelectorRemoveWhitelistedPool} {
		h.Eq(keeper.PoolManagerRole.Uint64(), keeper.GetTargetFunctionRole(keeper.WhitelistTarget, selector).Uint64())
	}

	h.Info("ExecuteGroup, ForceCancelOrder: DCA_ORDER_KEEPER")
	println()
}

func setTokenMinimum(cur realm) {
	println("[SCENARIO] 2. The manager sets a FOO minimum; the keeper cannot")

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-016]", func() { dca.SetTokenMinAmountPerExecution(cross(cur), h.FooPath, 5_000) })

	testing.SetRealm(managerRealm)
	dca.SetTokenMinAmountPerExecution(cross(cur), h.FooPath, 5_000)
	h.Eq(int64(5_000), dca.GetTokenMinAmountPerExecution(h.FooPath))
	h.Eq(int64(5_000), dca.GetMinAmountPerExecution(h.FooPath))
	h.Eq(dca.GetConfig().MinAmountPerExecution(), dca.GetMinAmountPerExecution(h.BarPath))
	h.Info("SetTokenMinAmountPerExecution FOO 5000 by manager")

	testing.SetRealm(alice)
	h.Fund(0, cur, h.FooPath, 4_999*2)
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 4_999, 2) })
	h.Info("CreateOrder of 4999 FOO per round by alice: rejected")

	h.Fund(0, cur, h.FooPath, 5_000*3)
	dca.CreateOrder(cross(cur), h.FooPath, h.BarPath, h.Minute, 0, 5_000, 3)
	h.Info("CreateOrder of 5000 FOO per round, 3 rounds, by alice: order #1")
	println()
}

func runWithinThePriceLimit(cur realm) {
	println("[SCENARIO] 3. Rounds sell only within the pair price limit, whatever amountOutMin is")

	skipToSlot(groupID)

	// 1% above the one-for-one pool price: no pool can sell at that rate.
	testing.SetRealm(managerRealm)
	dca.SetPairPriceLimit(cross(cur), h.FooPath, h.BarPath, rateX128(10_100))
	h.Info("SetPairPriceLimit FOO>BAR 1% above the pool rate by manager")

	quote := dca.GetExecutionQuote(groupID)
	h.Eq("", h.Field(quote, "selectedPool"))
	h.Eq(rateX128(10_100), h.Field(quote, "minOutputPerInputX128"))

	testing.SetRealm(managerRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-016]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-017]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0) })
	h.Info("ExecuteGroup by keeper: no eligible pool")

	// 5% under it: the round runs with no keeper floor.
	testing.SetRealm(managerRealm)
	dca.SetPairPriceLimit(cross(cur), h.FooPath, h.BarPath, rateX128(9_500))
	limit, _ := dca.GetPairPriceLimit(h.FooPath, h.BarPath)
	h.Eq(rateX128(9_500), limit)
	h.Info("SetPairPriceLimit FOO>BAR 5% below the pool rate by manager")

	testing.SetRealm(h.KeeperRealm)

	amountIn, amountOut := dca.ExecuteGroup(cross(cur), groupID, 0, 0, 0)
	h.Eq(int64(5_000), amountIn)

	// Pool output >= 95% of the input; the execution fee is taken after.
	executionFee := (4_750 * dca.GetExecutionFeeRate()) / h.BPS
	h.Ok(amountOut >= 4_750-executionFee-1, ufmt.Sprintf("round output %d below the limit", amountOut))
	h.Info(ufmt.Sprintf("ExecuteGroup by keeper with amountOutMin 0: sold %d FOO within the limit", amountIn))
	println()
}

func forceCancelAnOrder(cur realm) {
	println("[SCENARIO] 4. The keeper force-cancels a blocking order; the owner receives the refund and output")

	testing.SetRealm(managerRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-016]", func() { dca.ForceCancelOrder(cross(cur), 1) })

	// A healthy order cannot be force-cancelled.
	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-028]", func() { dca.ForceCancelOrder(cross(cur), 1) })
	h.Info("ForceCancelOrder #1 by keeper while it blocks nothing: rejected")

	// Raising the FOO minimum above the order's amount makes it eligible.
	testing.SetRealm(managerRealm)
	dca.SetTokenMinAmountPerExecution(cross(cur), h.FooPath, 5_001)
	h.Info("SetTokenMinAmountPerExecution FOO 5001 by manager")

	aliceFoo := h.BalanceOf(h.FooPath, alice.Address())
	aliceBar := h.BalanceOf(h.BarPath, alice.Address())
	keeperFoo := h.BalanceOf(h.FooPath, h.KeeperAddr)

	testing.SetRealm(h.KeeperRealm)

	refunded, claimed := dca.ForceCancelOrder(cross(cur), 1)

	h.Eq(int64(10_000), refunded)
	h.Ok(claimed > 0, "the executed round's output is paid")
	h.Eq(refunded, h.BalanceOf(h.FooPath, alice.Address())-aliceFoo)
	h.Eq(claimed, h.BalanceOf(h.BarPath, alice.Address())-aliceBar)
	h.Eq(keeperFoo, h.BalanceOf(h.FooPath, h.KeeperAddr))
	h.Ok(!dca.ExistsOrder(1), "the order is closed")
	h.Info("ForceCancelOrder #1 by keeper: 10000 FOO refunded and the round's BAR paid to alice")
	println()
}

// rateX128 returns bps/10000 of the one-for-one rate, in Q128.
func rateX128(bps int64) string {
	return u256.MulDiv(u256.Zero().Lsh(u256.One(), 128), u256.NewUint(uint64(bps)), u256.NewUint(10_000)).ToString()
}

// skipToSlot skips blocks (5s each) until the group's next round is due.
func skipToSlot(groupID string) {
	group, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	wait := group.NextExecutionTimestamp() - time.Now().Unix()
	if wait < 5 {
		wait = 5
	}

	testing.SkipHeights((wait + 4) / 5)
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper
//
// [SCENARIO] 1. Deployment assigns rounds and force cancellations to keepers, settings to managers
// [INFO] ExecuteGroup, ForceCancelOrder: DCA_ORDER_KEEPER
//
// [SCENARIO] 2. The manager sets a FOO minimum; the keeper cannot
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
// [INFO] SetTokenMinAmountPerExecution FOO 5000 by manager
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-004]"
// [INFO] CreateOrder of 4999 FOO per round by alice: rejected
// [INFO] CreateOrder of 5000 FOO per round, 3 rounds, by alice: order #1
//
// [SCENARIO] 3. Rounds sell only within the pair price limit, whatever amountOutMin is
// [INFO] SetPairPriceLimit FOO>BAR 1% above the pool rate by manager
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-017]"
// [INFO] ExecuteGroup by keeper: no eligible pool
// [INFO] SetPairPriceLimit FOO>BAR 5% below the pool rate by manager
// [INFO] ExecuteGroup by keeper with amountOutMin 0: sold 5000 FOO within the limit
//
// [SCENARIO] 4. The keeper force-cancels a blocking order; the owner receives the refund and output
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-016]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-DCA-028]"
// [INFO] ForceCancelOrder #1 by keeper while it blocks nothing: rejected
// [INFO] SetTokenMinAmountPerExecution FOO 5001 by manager
// [INFO] ForceCancelOrder #1 by keeper: 10000 FOO refunded and the round's BAR paid to alice
//
// [SCENARIO] done
