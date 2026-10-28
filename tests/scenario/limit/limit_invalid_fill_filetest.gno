// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _    = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm      = testing.NewUserRealm(adminAddr)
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
	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, aliceAddr, 5_000_000_000)
	h.Fund(0, cur, fooPath, bobAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, bobAddr, 5_000_000_000)
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "10000000")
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

	h.Eq(uint64(1), aliceOrderID)
	h.Eq(uint64(2), bobOrderID)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	escrowBeforeInvalid := foo.BalanceOf(lo.Address())
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	outputEscrowBefore := bar.BalanceOf(lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), aliceOrderID, 0, routeArr, "100")
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrder(cross(cur), aliceOrderID, 1001, routeArr, "100")
	})
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	h.Eq(bobFooBefore-1000, foo.BalanceOf(bobAddr))
	h.Eq(aliceBarBefore, bar.BalanceOf(aliceAddr))
	h.Eq(bobBarBefore, bar.BalanceOf(bobAddr))
	h.Eq(protocolFeeBarBefore, bar.BalanceOf(protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(escrowBeforeInvalid, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetOrder(aliceOrderID).FilledInput())
	h.Eq(int64(0), lo.GetOrder(bobOrderID).FilledInput())
	println("[EXPECTED] rejected fill amounts 0 and 1001; unchanged order fills", lo.GetOrder(aliceOrderID).FilledInput(), lo.GetOrder(bobOrderID).FilledInput(), "input escrow delta", foo.BalanceOf(lo.Address())-escrowBeforeInvalid)
	println("[RESULT] rejected fills left global/owner indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "output escrow delta", bar.BalanceOf(lo.Address())-outputEscrowBefore, "protocol-fee/keeper deltas", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore, bar.BalanceOf(keeperAddr)-keeperBarBefore)
}

// Output:
// [SCENARIO] Invalid zero and over-sized fills leave both orders and token balances unchanged
// [EXPECTED] rejected fill amounts 0 and 1001; unchanged order fills 0 0 input escrow delta 0
// [RESULT] rejected fills left global/owner indexes 2 2 output escrow delta 0 protocol-fee/keeper deltas 0 0
