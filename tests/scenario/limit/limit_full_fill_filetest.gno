// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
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
	aliceAddr       = testutils.TestAddress("fill-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("fill-keeper")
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
	testing.SetRealm(aliceRealm)
	h.Mint(0, cur, fee500, "1000000")
	testing.SetRealm(adminRealm)
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	testing.SetRealm(keeperRealm)
	h.Aborts(0, cur, "unauthorized", func() {
		lo.SetMinMakingAmount(cross(cur), 1000)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	testing.SetRealm(adminRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetMinMakingAmount(cross(cur), 0)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetMinMakingAmount(cross(cur), -1)
	})
	h.Eq(int64(100), lo.GetConfig().MinMakingAmount())
	lo.SetMinMakingAmount(cross(cur), 1000)
	h.Eq(int64(1000), lo.GetConfig().MinMakingAmount())
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] Full fill settles the entire escrowed order and removes both indexes")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	allowanceBeforeRejectedCreate := foo.Allowance(aliceAddr, lo.Address())

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-004]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 999, 900, 0, time.Now().Unix()+3600)
	})
	h.Eq(aliceFooBefore, foo.BalanceOf(aliceAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(allowanceBeforeRejectedCreate, foo.Allowance(aliceAddr, lo.Address()))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrder(1) == nil)
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	secondOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(uint64(1), orderID)
	h.Eq(uint64(2), secondOrderID)
	h.Eq(int64(1000), lo.GetOrder(orderID).MakingAmount())
	h.Eq(int64(1000), lo.GetOrder(secondOrderID).MakingAmount())
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 2000)

	testing.SetRealm(adminRealm)
	lo.SetMinMakingAmount(cross(cur), 2000)
	h.Eq(int64(2000), lo.GetConfig().MinMakingAmount())
	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	actualInput, grossOutput := lo.ExecuteOrder(cross(cur), orderID, 1000, routeArr, "100")
	fee := h.FeeFor(grossOutput, feeRate)

	h.Eq(int64(1000), actualInput)
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))

	if bar.BalanceOf(protocolFeeAddr) < protocolFeeBarBefore+fee {
		panic("protocol_fee must receive the full-fill execution fee")
	}

	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 1000)
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(orderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	println("[INFO] full fill: input", actualInput, "gross output", grossOutput, "fee", fee, "owner net", bar.BalanceOf(aliceAddr)-aliceBarBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())

	testing.SetRealm(keeperRealm)

	protocolFeeAfterFill := bar.BalanceOf(protocolFeeAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-010]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 1, routeArr, "100")
	})
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(aliceAddr))
	h.Eq(protocolFeeAfterFill, bar.BalanceOf(protocolFeeAddr))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 2000, 1000)
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(secondOrderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, secondOrderID)))

	partialInput, _ := lo.ExecuteOrder(cross(cur), secondOrderID, 400, routeArr, "100")
	h.Eq(int64(400), partialInput)
	h.Eq(int64(400), lo.GetOrder(secondOrderID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(secondOrderID).RemainingInput())
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(int64(2000), lo.GetConfig().MinMakingAmount())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	testing.SetRealm(aliceRealm)
	h.Eq(int64(600), lo.CancelOrder(cross(cur), secondOrderID))
	h.Eq(true, lo.GetOrder(secondOrderID) == nil)
	h.OrderIndexes(false, lo.GetOrders().Has(plimit.OrderKey(secondOrderID)), lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, secondOrderID)))
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1400, 0)

	nextOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 2000, 1800, 0, time.Now().Unix()+3600)
	h.Eq(uint64(3), nextOrderID)
	h.Eq(int64(2000), lo.GetOrder(nextOrderID).MakingAmount())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	println("[RESULT] next order ID after full settlement:", nextOrderID, "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore)
}

// Output:
// [SCENARIO] Full fill settles the entire escrowed order and removes both indexes
// [INFO] full fill: input 1000 gross output 997 fee 1 owner net 996 live indexes 1 1
// [RESULT] next order ID after full settlement: 3 live indexes: 1 1 input escrow: 2000
