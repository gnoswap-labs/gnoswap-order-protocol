// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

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

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var t = &testing.T{}

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr       = testutils.TestAddress("invalid-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	bobAddr         = testutils.TestAddress("invalid-bob")
	bobRealm        = testing.NewUserRealm(bobAddr)
	keeperAddr      = testutils.TestAddress("invalid-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] Invalid zero and over-sized fills leave both orders and token balances unchanged")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	aliceOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore := foo.BalanceOf(bobAddr)
	bobBarBefore := bar.BalanceOf(bobAddr)
	bobOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	eq(uint64(1), aliceOrderID)
	eq(uint64(2), bobOrderID)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	escrowBeforeInvalid := foo.BalanceOf(lo.Address())
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	outputEscrowBefore := bar.BalanceOf(lo.Address())

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), aliceOrderID, 0, routeArr, "100")
	})
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), aliceOrderID, 1001, routeArr, "100")
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	eq(aliceBarBefore, bar.BalanceOf(aliceAddr))
	eq(bobBarBefore, bar.BalanceOf(bobAddr))
	eq(protocolFeeBarBefore, bar.BalanceOf(protocolFeeAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(escrowBeforeInvalid, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(int64(0), lo.GetOrder(aliceOrderID).FilledInput())
	eq(int64(0), lo.GetOrder(bobOrderID).FilledInput())
	println("[EXPECTED] rejected fill amounts 0 and 1001; unchanged order fills", lo.GetOrder(aliceOrderID).FilledInput(), lo.GetOrder(bobOrderID).FilledInput(), "input escrow delta", foo.BalanceOf(lo.Address())-escrowBeforeInvalid)
	println("[RESULT] rejected fills left global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "output escrow delta", bar.BalanceOf(lo.Address())-outputEscrowBefore, "protocol-fee/keeper deltas", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore, bar.BalanceOf(keeperAddr)-keeperBarBefore)
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)
	tokenFaucet(cur, fooPath, bobAddr)
	tokenFaucet(cur, barPath, bobAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(cross(cur), barPath, fooPath, fee500, -10000, 10000, "10000000", "10000000", "0", "0", time.Now().Unix()+3600, aliceAddr, "")
}

func tokenFaucet(cur realm, tokenPath string, to address) {
	testing.SetRealm(adminRealm)

	const amount int64 = 5_000_000_000
	if tokenPath == fooPath {
		foo.Transfer(cross(cur), to, amount)
	} else if tokenPath == barPath {
		bar.Transfer(cross(cur), to, amount)
	}
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

// Output:
// [SCENARIO] Invalid zero and over-sized fills leave both orders and token balances unchanged
// [EXPECTED] rejected fill amounts 0 and 1001; unchanged order fills 0 0 input escrow delta 0
// [RESULT] rejected fills left global/owner indexes 2 2 output escrow delta 0 protocol-fee/keeper deltas 0 0
