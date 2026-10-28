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
	aliceAddr       = testutils.TestAddress("fill-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("fill-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] Full fill settles the entire escrowed order and removes both indexes")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	eq(uint64(1), orderID)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	actualInput, grossOutput := lo.ExecuteOrder(cross(cur), orderID, 1000, routeArr, "100")
	fee := feeFor(grossOutput, 50)

	eq(int64(1000), actualInput)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+fee {
		panic("protocol_fee must receive the full-fill execution fee")
	}

	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(true, lo.GetOrder(orderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	println("[INFO] full fill: input", actualInput, "gross output", grossOutput, "fee", fee, "owner net", bar.BalanceOf(aliceAddr)-aliceBarBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	testing.SetRealm(keeperRealm)

	protocolFeeAfterFill := bar.BalanceOf(protocolFeeAddr)

	aborts(cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 1, routeArr, "100")
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	eq(protocolFeeAfterFill, bar.BalanceOf(protocolFeeAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())

	testing.SetRealm(aliceRealm)

	nextOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	eq(uint64(2), nextOrderID)
	eq(int64(1000), lo.GetOrder(nextOrderID).MakingAmount())
	eq(1, lo.GetOrders().Size())
	eq(1, lo.GetOrdersByOwner().Size())
	println("[RESULT] next order ID after full settlement:", nextOrderID, "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore)
}

func setupPoolAndLiquidity(cur realm) {
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	tokenFaucet(cur, fooPath, aliceAddr)
	tokenFaucet(cur, barPath, aliceAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(cross(cur), barPath, fooPath, fee500, -10000, 10000, "1000000", "1000000", "0", "0", time.Now().Unix()+3600, aliceAddr, "")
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

func feeFor(cumulativeOutput int64, executionFeeBps int64) int64 {
	return cumulativeOutput * executionFeeBps / 10000
}
func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Full fill settles the entire escrowed order and removes both indexes
// [INFO] full fill: input 1000 gross output 997 fee 4 owner net 993 live indexes 0 0
// [RESULT] next order ID after full settlement: 2 live indexes: 1 1 input escrow: 1000
