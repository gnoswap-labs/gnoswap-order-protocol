// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"strconv"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	slippageRejectFeeTier             uint32 = 500
	slippageRejectApprove             int64  = 9223372036854775806
	slippageRejectAmount              int64  = 10000
	slippageRejectExecutionFeeRate    int64  = 15
	slippageRejectOwnerNetMinimum     int64  = 9500
	slippageRejectMinimumRouterOutput int64  = 9514
)

var (
	slippageRejectAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	slippageRejectAdminRealm  = testing.NewUserRealm(slippageRejectAdminAddr)
	slippageRejectPoolAddr    = access.MustGetAddress(prbac.ROLE_POOL.String())
	slippageRejectRouterAddr  = access.MustGetAddress(prbac.ROLE_ROUTER.String())
	slippageRejectOwnerAddr   = testutils.TestAddress("slippage-alice")
	slippageRejectOwnerRealm  = testing.NewUserRealm(slippageRejectOwnerAddr)
	slippageRejectBobAddr     = testutils.TestAddress("slippage-bob")
	slippageRejectBobRealm    = testing.NewUserRealm(slippageRejectBobAddr)
	slippageRejectKeeperAddr  = testutils.TestAddress("slippage-keeper")
	slippageRejectKeeperRealm = testing.NewUserRealm(slippageRejectKeeperAddr)
	slippageRejectFooPath     = "gno.land/r/onbloc/foo.FOO"
	slippageRejectBarPath     = "gno.land/r/onbloc/bar.BAR"
	forwardRouteArr           string
	orderID                   uint64
	ownerFooBefore            int64
	fooEscrowBefore           int64
	initialRouteQuote         int64
	minimumRouterOutput       int64
)

func main(cur realm) {
	setupRejectedMinimum(cur)
	createMinimumOutputOrder(cur)
	movePoolBeforeKeeperFill(cur)
	rejectBelowMinimum(cur)
	println("[SCENARIO] done")
}

func setupRejectedMinimum(cur realm) {
	h.RegisterName(slippageRejectAdminAddr, "admin")
	h.RegisterName(slippageRejectOwnerAddr, "owner")
	h.RegisterName(slippageRejectBobAddr, "swap trader")
	h.RegisterName(slippageRejectKeeperAddr, "keeper")

	testing.SetRealm(slippageRejectAdminRealm)
	h.CreatePool(0, cur, slippageRejectFeeTier)
	h.Fund(0, cur, slippageRejectFooPath, slippageRejectOwnerAddr, 5_000_000_000)
	h.Fund(0, cur, slippageRejectBarPath, slippageRejectOwnerAddr, 5_000_000_000)
	testing.SetRealm(slippageRejectOwnerRealm)
	foo.Approve(cross(cur), slippageRejectPoolAddr, slippageRejectApprove)
	bar.Approve(cross(cur), slippageRejectPoolAddr, slippageRejectApprove)
	position.Mint(
		cross(cur), slippageRejectBarPath, slippageRejectFooPath, slippageRejectFeeTier,
		-50000, 50000, "10000000", "10000000", "0", "0",
		time.Now().Unix()+3600, slippageRejectOwnerAddr, "",
	)
	testing.SetRealm(slippageRejectAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, slippageRejectKeeperAddr)
	router.SetSwapFee(cross(cur), 0)
	h.Eq(uint64(0), router.GetSwapFee())
	lo.SetExecutionFeeRate(cross(cur), slippageRejectExecutionFeeRate)
}

func createMinimumOutputOrder(cur realm) {
	println("[SCENARIO] 1. Create a forward order with a 9,500 owner-net minimum")

	forwardRouteArr = slippageRejectFooPath + ":" + slippageRejectBarPath + ":500"

	testing.SetRealm(slippageRejectOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), slippageRejectApprove)
	ownerFooBefore = foo.BalanceOf(slippageRejectOwnerAddr)
	fooEscrowBefore = foo.BalanceOf(lo.Address())

	orderID = h.Create(
		0, cur, slippageRejectFooPath, slippageRejectBarPath,
		slippageRejectAmount, slippageRejectOwnerNetMinimum, 0, time.Now().Unix()+86400,
	)
	h.Eq(uint64(1), orderID)
	h.Eq(ownerFooBefore-slippageRejectAmount, foo.BalanceOf(slippageRejectOwnerAddr))

	order := lo.GetOrder(orderID)
	h.Eq(int64(slippageRejectAmount), order.MakingAmount())
	h.Eq(slippageRejectOwnerNetMinimum, order.TakingAmount())
	h.Eq(int64(0), order.SlippageBps())
	h.Eq(plimit.OrderStatusOpen, order.Status(time.Now().Unix()))
	h.Eq(int64(slippageRejectAmount), order.RemainingInput())
	h.Eq(fooEscrowBefore+slippageRejectAmount, foo.BalanceOf(lo.Address()))

	expectedRouterMinimum := (slippageRejectOwnerNetMinimum-1)*10000/
		(10000-slippageRejectExecutionFeeRate) + 1
	h.Eq(slippageRejectMinimumRouterOutput, expectedRouterMinimum)

	actualRouterMinimum, err := order.GetMinimumOutput(slippageRejectAmount)
	if err != nil {
		panic(err.Error())
	}

	minimumRouterOutput = actualRouterMinimum
	h.Eq(expectedRouterMinimum, minimumRouterOutput)
	h.Detail("owner-net order minimum", h.Amount(slippageRejectOwnerNetMinimum, slippageRejectBarPath))
	h.Detail("fee-adjusted Router minimum", h.Amount(minimumRouterOutput, slippageRejectBarPath))
	h.PrintConfig()

	quotedInput, quotedOutput, err := router.DrySwapRoute(
		slippageRejectFooPath, slippageRejectBarPath, strconv.FormatInt(slippageRejectAmount, 10),
		"EXACT_IN", forwardRouteArr, "100", "1",
	)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(strconv.FormatInt(slippageRejectAmount, 10), quotedInput)

	initialRouteQuote, err = strconv.ParseInt(quotedOutput, 10, 64)
	if err != nil {
		panic(err.Error())
	}

	h.Ok(initialRouteQuote > 0, "pre-move Router quote must be positive")
	h.Ok(initialRouteQuote >= minimumRouterOutput, "pre-move Router quote must meet the fee-adjusted minimum")

	println()
}

func movePoolBeforeKeeperFill(cur realm) {
	println("[SCENARIO] 2. A separate exact-input swap moves the pool before the keeper fill")
	testing.SetRealm(slippageRejectAdminRealm)
	h.Fund(0, cur, slippageRejectFooPath, slippageRejectBobAddr, 5_000_000_000)
	testing.SetRealm(slippageRejectBobRealm)
	foo.Approve(cross(cur), slippageRejectRouterAddr, slippageRejectApprove)
	bobFooBeforeSwap := foo.BalanceOf(slippageRejectBobAddr)
	bobBarBeforeSwap := bar.BalanceOf(slippageRejectBobAddr)

	router.ExactInSingleSwapRoute(
		cross(cur),
		slippageRejectFooPath,
		slippageRejectBarPath,
		"5000000",
		forwardRouteArr,
		"1",
		"0",
		time.Now().Unix()+300,
		"",
	)

	quotedInput, quotedOutput, err := router.DrySwapRoute(
		slippageRejectFooPath, slippageRejectBarPath, strconv.FormatInt(slippageRejectAmount, 10),
		"EXACT_IN", forwardRouteArr, "100", "1",
	)
	if err != nil {
		panic(err.Error())
	}

	h.Eq(strconv.FormatInt(slippageRejectAmount, 10), quotedInput)

	afterSwapQuote, err := strconv.ParseInt(quotedOutput, 10, 64)
	if err != nil {
		panic(err.Error())
	}

	h.Ok(afterSwapQuote > 0, "post-move Router quote must be positive")
	h.Ok(initialRouteQuote >= minimumRouterOutput, "pre-move Router quote must meet the fee-adjusted minimum")
	h.Ok(afterSwapQuote < minimumRouterOutput, "external swap must move the Router quote below the fee-adjusted minimum")

	h.Eq(slippageRejectAmount, lo.GetOrder(orderID).RemainingInput())
	h.Eq(fooEscrowBefore+slippageRejectAmount, foo.BalanceOf(lo.Address()))
	h.Eq(ownerFooBefore-slippageRejectAmount, foo.BalanceOf(slippageRejectOwnerAddr))
	h.Info("External swap shifts the route output")
	h.Detail("swap input", h.Amount(bobFooBeforeSwap-foo.BalanceOf(slippageRejectBobAddr), slippageRejectFooPath))
	h.Detail("swap output", h.Amount(bar.BalanceOf(slippageRejectBobAddr)-bobBarBeforeSwap, slippageRejectBarPath))
	h.Detail("owner-net order minimum", h.Amount(slippageRejectOwnerNetMinimum, slippageRejectBarPath))
	h.Detail("fee-adjusted Router minimum", h.Amount(minimumRouterOutput, slippageRejectBarPath))
	h.Detail("pre-move Router quote", h.Amount(initialRouteQuote, slippageRejectBarPath))
	h.Detail("post-move Router quote", h.Amount(afterSwapQuote, slippageRejectBarPath))
	h.Detail("order ID", orderID)
	h.Detail("remaining input", h.Amount(lo.GetOrder(orderID).RemainingInput(), slippageRejectFooPath))
	h.Detail("input escrow", h.Amount(foo.BalanceOf(lo.Address())-fooEscrowBefore, slippageRejectFooPath))

	println()
}

func rejectBelowMinimum(cur realm) {
	// revive does not roll back VM state; node tests cover transaction atomicity.
	println("[SCENARIO] 3. Verify the order minimum-output rejection; transaction rollback is checked separately on a node")
	testing.SetRealm(slippageRejectKeeperRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-016]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, slippageRejectAmount, forwardRouteArr, "0")
	})
	h.Info("Minimum-output rejection")
	h.Detail("scope", "error code only; post-revive VM state is not rollback evidence")
	h.Detail("rollback reference", "limit_minimum_output_rollback.txtar")

	println()
}

// Output:
// [SCENARIO] 1. Create a forward order with a 9,500 owner-net minimum
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 10000 FOO, minimum output 9500 BAR
//     debited : 10000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 10000 FOO for 9500 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234654290
//     settled : filled 0 FOO, refunded 0 FOO, remaining 10000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 10000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//     owner-net order minimum: 9500 BAR
//     fee-adjusted Router minimum: 9514 BAR
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
//
// [SCENARIO] 2. A separate exact-input swap moves the pool before the keeper fill
// [INFO] External swap shifts the route output
//     swap input: 5000000 FOO
//     swap output: 3425939 BAR
//     owner-net order minimum: 9500 BAR
//     fee-adjusted Router minimum: 9514 BAR
//     pre-move Router quote: 9985 BAR
//     post-move Router quote: 4694 BAR
//     order ID: 1
//     remaining input: 10000 FOO
//     input escrow: 10000 FOO
//
// [SCENARIO] 3. Verify the order minimum-output rejection; transaction rollback is checked separately on a node
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-016]"
// [INFO] Minimum-output rejection
//     scope   : error code only; post-revive VM state is not rollback evidence
//     rollback reference: limit_minimum_output_rollback.txtar
//
// [SCENARIO] done
