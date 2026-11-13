// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	"gno.land/r/gnoswap/position"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

var t = &testing.T{}

type haltScenario struct {
	admin        address
	owner        address
	executor     address
	route        string
	orderID      uint64
	outputBefore int64
}

func main(cur realm) {
	scenario := setupHaltScenario(cur)
	checkHaltPolicy(cur, &scenario)
	reconcileHaltScenario(cur, &scenario)
}

func setupHaltScenario(cur realm) haltScenario {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	owner := testutils.TestAddress("limit-halt-owner")
	executor := testutils.TestAddress("limit-halt-executor")
	poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
	inputToken := "gno.land/r/onbloc/foo.FOO"
	outputToken := "gno.land/r/onbloc/bar.BAR"
	route := inputToken + ":" + outputToken + ":500"

	const approve int64 = 9223372036854775806

	testing.SetRealm(testing.NewUserRealm(admin))
	h.RegisterFeeCaller(0, cur)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, executor)
	lo.SetExecutionFeeRate(cross(cur), 0)
	gns.Approve(cross(cur), poolAddress, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), inputToken, outputToken, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	h.WhitelistPool(0, cur, inputToken, outputToken, 500)
	foo.Transfer(cross(cur), owner, 10_000_000)
	bar.Transfer(cross(cur), owner, 10_000_000)

	testing.SetRealm(testing.NewUserRealm(owner))
	foo.Approve(cross(cur), poolAddress, approve)
	bar.Approve(cross(cur), poolAddress, approve)
	position.Mint(cross(cur), inputToken, outputToken, 500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, owner, "")
	foo.Approve(cross(cur), lo.Address(), approve)
	orderID := lo.CreateOrder(cross(cur), inputToken, outputToken, 1000, 900, 0, time.Now().Unix()+3600, inputToken)
	outputBefore := bar.BalanceOf(owner)

	return haltScenario{
		admin:        admin,
		owner:        owner,
		executor:     executor,
		route:        route,
		orderID:      orderID,
		outputBefore: outputBefore,
	}
}

func checkHaltPolicy(cur realm, scenario *haltScenario) {
	for _, target := range []string{halt.TargetLimit, halt.TargetAll} {
		testing.SetRealm(testing.NewUserRealm(scenario.admin))
		halt.SetHalted(cross(cur), target, halt.OperationWithdraw, true)

		testing.SetRealm(testing.NewUserRealm(scenario.owner))
		expectHalt(cur, func() { lo.CancelOrder(cross(cur), scenario.orderID) })
		expectHalt(cur, func() { lo.CleanupExpiredOrders(cross(cur), 0, 10) })

		testing.SetRealm(testing.NewUserRealm(scenario.executor))

		amountIn, amountOut := lo.ExecuteOrder(cross(cur), scenario.orderID, 200, 500, "0")
		equal(int64(200), amountIn)

		if amountOut < 180 {
			panic("execution did not satisfy the order minimum")
		}

		scenario.outputBefore += amountOut
		equal(scenario.outputBefore, bar.BalanceOf(scenario.owner))

		testing.SetRealm(testing.NewUserRealm(scenario.admin))
		halt.SetHalted(cross(cur), target, halt.OperationExecute, true)
		testing.SetRealm(testing.NewUserRealm(scenario.executor))
		expectHalt(cur, func() { lo.ExecuteOrder(cross(cur), scenario.orderID, 200, 500, "0") })

		testing.SetRealm(testing.NewUserRealm(scenario.admin))
		halt.SetHalted(cross(cur), target, halt.OperationExecute, false)
		halt.SetHalted(cross(cur), target, halt.OperationWithdraw, false)
	}
}

func reconcileHaltScenario(cur realm, scenario *haltScenario) {
	equal(int64(400), lo.GetOrder(scenario.orderID).FilledInput())
	equal(int64(600), foo.BalanceOf(lo.Address()))
	testing.SetRealm(testing.NewUserRealm(scenario.owner))
	equal(int64(600), lo.CancelOrder(cross(cur), scenario.orderID))
	equal(int64(0), foo.BalanceOf(lo.Address()))
	equal(true, lo.GetOrder(scenario.orderID) == nil)
	println("execute ignores target and global withdraw halts; execute halts and refund guards remain enforced")
}

func equal(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func expectHalt(cur realm, call func()) {
	if !uassert.AbortsContains(t, cur, "[GNOSWAP-ORDER-LIMIT-022]", call) {
		panic("expected order halt rejection")
	}
}

// Output:
// execute ignores target and global withdraw halts; execute halts and refund guards remain enforced
