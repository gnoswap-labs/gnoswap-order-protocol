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
	adminAddr, _         = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm           = testing.NewUserRealm(adminAddr)
	aliceAddr            = testutils.TestAddress("invalid-alice")
	aliceRealm           = testing.NewUserRealm(aliceAddr)
	bobAddr              = testutils.TestAddress("invalid-bob")
	bobRealm             = testing.NewUserRealm(bobAddr)
	keeperAddr           = testutils.TestAddress("invalid-keeper")
	keeperRealm          = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr      = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath              = "gno.land/r/onbloc/foo.FOO"
	barPath              = "gno.land/r/onbloc/bar.BAR"
	aliceOrderID         uint64
	bobOrderID           uint64
	aliceFooBefore       int64
	aliceBarBefore       int64
	bobFooBefore         int64
	bobBarBefore         int64
	escrowBeforeInvalid  int64
	protocolFeeBarBefore int64
	keeperBarBefore      int64
	outputEscrowBefore   int64
)

func main(cur realm) {
	setup(cur)
	createOrders(cur)
	attemptInvalidFills(cur)
	verifyInvalidFillsUnchanged()

	println("[SCENARIO] done")
}

func setup(cur realm) {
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

	h.RegisterName(adminAddr, "admin")
	h.RegisterName(aliceAddr, "alice")
	h.RegisterName(bobAddr, "bob")
	h.RegisterName(keeperAddr, "keeper")

	println()
}

func createOrders(cur realm) {
	println("[SCENARIO] 1. Create two open orders before the keeper submits invalid fill sizes")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore = foo.BalanceOf(aliceAddr)
	aliceBarBefore = bar.BalanceOf(aliceAddr)
	aliceOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), 1000)
	bobFooBefore = foo.BalanceOf(bobAddr)
	bobBarBefore = bar.BalanceOf(bobAddr)
	bobOrderID = h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(uint64(1), aliceOrderID)
	h.Eq(uint64(2), bobOrderID)

	println()
}

func attemptInvalidFills(cur realm) {
	println("[SCENARIO] 2. Keeper attempts zero-input and over-remaining fills")
	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	escrowBeforeInvalid = foo.BalanceOf(lo.Address())
	protocolFeeBarBefore = bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore = bar.BalanceOf(keeperAddr)
	outputEscrowBefore = bar.BalanceOf(lo.Address())

	h.Info("keeper attempts invalid fill sizes")
	h.Detail("zero input", int64(0))
	h.Detail("over-remaining input", int64(1001))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrderSingle(cross(cur), aliceOrderID, 0, routeArr, "0")
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrderSingle(cross(cur), aliceOrderID, 1001, routeArr, "0")
	})

	println()
}

func verifyInvalidFillsUnchanged() {
	println("[SCENARIO] 3. Confirm rejected fills left both orders and all balances unchanged")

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
	h.Info("invalid fills preserved both open orders and all balances")
	h.Detail("alice output delta", bar.BalanceOf(aliceAddr)-aliceBarBefore)
	h.Detail("bob output delta", bar.BalanceOf(bobAddr)-bobBarBefore)
	h.Detail("input escrow delta", foo.BalanceOf(lo.Address())-escrowBeforeInvalid)
	h.Detail("output escrow delta", bar.BalanceOf(lo.Address())-outputEscrowBefore)
	h.Detail("protocol fee delta", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBefore)
	h.Detail("keeper output delta", bar.BalanceOf(keeperAddr)-keeperBarBefore)
	h.PrintOrder(aliceOrderID)
	h.PrintOrder(bobOrderID)
	h.PrintEscrow()

	println()
}

// Output:
//
// [SCENARIO] 1. Create two open orders before the keeper submits invalid fill sizes
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from alice
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by bob
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from bob
//     order   : #2 by bob, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. Keeper attempts zero-input and over-remaining fills
// [INFO] keeper attempts invalid fill sizes
//     zero input: 0
//     over-remaining input: 1001
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-014]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-014]"
//
// [SCENARIO] 3. Confirm rejected fills left both orders and all balances unchanged
// [INFO] invalid fills preserved both open orders and all balances
//     alice output delta: 0
//     bob output delta: 0
//     input escrow delta: 0
//     output escrow delta: 0
//     protocol fee delta: 0
//     keeper output delta: 0
//     order   : #1 by alice, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     order   : #2 by bob, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 2000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] done
