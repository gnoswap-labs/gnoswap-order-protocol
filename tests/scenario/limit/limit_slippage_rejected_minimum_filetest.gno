// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	slippageRejectFeeTier uint32 = 500
	slippageRejectApprove int64  = 9223372036854775806
	slippageRejectAmount  int64  = 10000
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
)

var slippageRejectTest = &testing.T{}

func main(cur realm) {
	slippageRejectSetupPoolAndLiquidity(cur)
	testing.SetRealm(slippageRejectAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, slippageRejectKeeperAddr)

	forwardRouteArr := slippageRejectFooPath + ":" + slippageRejectBarPath + ":500"

	testing.SetRealm(slippageRejectOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), slippageRejectApprove)
	ownerFooBefore := foo.BalanceOf(slippageRejectOwnerAddr)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), slippageRejectFooPath, slippageRejectBarPath,
		slippageRejectAmount, 9500, 0, time.Now().Unix()+86400,
	)
	eq(uint64(1), orderID)
	eq(ownerFooBefore-slippageRejectAmount, foo.BalanceOf(slippageRejectOwnerAddr))

	order := lo.GetOrder(orderID)
	eq(int64(slippageRejectAmount), order.MakingAmount())
	eq(int64(9500), order.TakingAmount())
	eq(int64(0), order.SlippageBps())
	eq(plimit.OrderStatusOpen, order.Status(time.Now().Unix()))
	eq(int64(slippageRejectAmount), order.RemainingInput())
	eq(fooEscrowBefore+slippageRejectAmount, foo.BalanceOf(lo.Address()))

	slippageRejectTokenFaucet(cur, slippageRejectFooPath, slippageRejectBobAddr)
	testing.SetRealm(slippageRejectBobRealm)
	foo.Approve(cross(cur), slippageRejectRouterAddr, slippageRejectApprove)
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

	eq(slippageRejectAmount, lo.GetOrder(orderID).RemainingInput())
	eq(fooEscrowBefore+slippageRejectAmount, foo.BalanceOf(lo.Address()))
	eq(ownerFooBefore-slippageRejectAmount, foo.BalanceOf(slippageRejectOwnerAddr))
	println("[SCENARIO] Full-input fill below the order minimum is rejected by the real Router")
	println("[INFO] pending exact-input order:", orderID, "remaining input:", lo.GetOrder(orderID).RemainingInput(), "input escrow:", foo.BalanceOf(lo.Address())-fooEscrowBefore)

	// revive catches the Router minimum-output abort but does not roll back VM state;
	// transaction-layer escrow/order/refund rollback is covered by the node lifecycle.
	testing.SetRealm(slippageRejectKeeperRealm)
	slippageRejectAborts(cur, "[GNOSWAP-ROUTER-001]", func() {
		lo.ExecuteOrder(cross(cur), orderID, slippageRejectAmount, forwardRouteArr, "100")
	})
	println("[RESULT] Router minimum-output rejection observed; revive state is not a transaction-rollback oracle")
}

func slippageRejectSetupPoolAndLiquidity(cur realm) {
	testing.SetRealm(slippageRejectAdminRealm)
	gns.Approve(cross(cur), slippageRejectPoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(
		cross(cur), slippageRejectBarPath, slippageRejectFooPath,
		slippageRejectFeeTier, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString(),
	)
	slippageRejectTokenFaucet(cur, slippageRejectFooPath, slippageRejectOwnerAddr)
	slippageRejectTokenFaucet(cur, slippageRejectBarPath, slippageRejectOwnerAddr)

	testing.SetRealm(slippageRejectOwnerRealm)
	foo.Approve(cross(cur), slippageRejectPoolAddr, slippageRejectApprove)
	bar.Approve(cross(cur), slippageRejectPoolAddr, slippageRejectApprove)
	position.Mint(
		cross(cur), slippageRejectBarPath, slippageRejectFooPath, slippageRejectFeeTier,
		-50000, 50000, "10000000", "10000000", "0", "0",
		time.Now().Unix()+3600, slippageRejectOwnerAddr, "",
	)
}

func slippageRejectTokenFaucet(cur realm, tokenPath string, to address) {
	testing.SetRealm(slippageRejectAdminRealm)

	const amount int64 = 5_000_000_000
	if tokenPath == slippageRejectFooPath {
		foo.Transfer(cross(cur), to, amount)
	} else if tokenPath == slippageRejectBarPath {
		bar.Transfer(cross(cur), to, amount)
	}
}

func slippageRejectAborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(slippageRejectTest, cur, code, fn) {
		panic("expected abort " + code)
	}
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Full-input fill below the order minimum is rejected by the real Router
// [INFO] pending exact-input order: 1 remaining input: 10000 input escrow: 10000
// [RESULT] Router minimum-output rejection observed; revive state is not a transaction-rollback oracle
