// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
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
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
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
	poolAddr, _     = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr       = testutils.TestAddress("pending-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("pending-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	router.SetSwapFee(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, true)
	println("[SCENARIO] Pending protocol fees survive order deletion and flush exactly once on a later fill")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	firstOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	eq(uint64(1), firstOrderID)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), firstOrderID, 400, routeArr, "100")
	firstFee := feeFor(firstOutput, 50)

	eq(int64(400), firstInput)
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(firstFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	println("[INFO] halted fee accrual: input", firstInput, "gross output", firstOutput, "pending fee", firstFee, "order remaining", lo.GetOrder(firstOrderID).RemainingInput())

	testing.SetRealm(aliceRealm)

	refundIn := lo.CancelOrder(cross(cur), firstOrderID)
	eq(int64(600), refundIn)
	eq(true, lo.GetOrder(firstOrderID) == nil)
	eq(false, lo.GetOrders().Has(plimit.OrderKey(firstOrderID)))
	eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, firstOrderID)))
	eq(aliceFooBefore-400, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(firstFee, lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore+firstFee, bar.BalanceOf(lo.Address()))
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	println("[EXPECTED] deleted order left pending fee:", lo.GetPendingProtocolFeeAmount(barPath), "owner refund:", refundIn, "input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore)

	testing.SetRealm(adminRealm)
	lo.SetExecutionFeeBps(cross(cur), 0)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeProtocolFee, false)
	testing.SetRealm(aliceRealm)

	secondOrderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	eq(uint64(2), secondOrderID)
	eq(int64(0), lo.GetOrder(secondOrderID).ExecutionFeeBps())
	eq(firstFee, lo.GetPendingProtocolFeeAmount(barPath))
	testing.SetRealm(keeperRealm)

	protocolFeeBarBeforeFlush := bar.BalanceOf(protocolFeeAddr)
	pendingBeforeFlush := lo.GetPendingProtocolFeeAmount(barPath)
	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), secondOrderID, 1000, routeArr, "100")
	eq(int64(1000), secondInput)
	eq(aliceFooBefore-1400, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+firstOutput-firstFee+secondOutput, bar.BalanceOf(aliceAddr))
	eq(pendingBeforeFlush, bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush)
	eq(int64(0), lo.GetPendingProtocolFeeAmount(barPath))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	eq(true, lo.GetOrder(secondOrderID) == nil)
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
	println("[RESULT] flushed pending fee:", pendingBeforeFlush, "protocol-fee delta:", bar.BalanceOf(protocolFeeAddr)-protocolFeeBarBeforeFlush, "pending:", lo.GetPendingProtocolFeeAmount(barPath), "live indexes:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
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

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Pending protocol fees survive order deletion and flush exactly once on a later fill
// [INFO] halted fee accrual: input 400 gross output 398 pending fee 1 order remaining 600
// [EXPECTED] deleted order left pending fee: 1 owner refund: 600 input escrow: 0
// [RESULT] flushed pending fee: 1 protocol-fee delta: 1 pending: 0 live indexes: 0 0
