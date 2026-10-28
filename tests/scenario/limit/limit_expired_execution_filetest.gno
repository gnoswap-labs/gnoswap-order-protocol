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
	aliceAddr       = testutils.TestAddress("expireexec-alice")
	aliceRealm      = testing.NewUserRealm(aliceAddr)
	keeperAddr      = testutils.TestAddress("expireexec-keeper")
	keeperRealm     = testing.NewUserRealm(keeperAddr)
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	fooPath         = "gno.land/r/onbloc/foo.FOO"
	barPath         = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	println("[SCENARIO] Execution after expiry is rejected without progress or refund")

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderExpiry := time.Now().Unix() + 600
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, orderExpiry)

	testing.SetRealm(keeperRealm)

	routeArr := fooPath + ":" + barPath + ":500"
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	firstFee := feeFor(firstOutput, 50)

	eq(int64(400), firstInput)
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	eq(int64(600), lo.GetOrder(orderID).RemainingInput())
	partialSnapshot := *lo.GetOrder(orderID)
	println("[INFO] before expiry: filled", partialSnapshot.FilledInput(), "gross output", partialSnapshot.GrossOutput(), "fee", partialSnapshot.ExecutionFee(), "remaining", partialSnapshot.RemainingInput())

	testing.SkipHeights(121)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 100, routeArr, "100")
	})

	orderAfterRejection := lo.GetOrder(orderID)
	eq(plimit.OrderStatusExpired, orderAfterRejection.Status(time.Now().Unix()))
	eq(int64(400), orderAfterRejection.FilledInput())
	eq(int64(600), orderAfterRejection.RemainingInput())
	eq(firstOutput, orderAfterRejection.GrossOutput())
	eq(firstFee, orderAfterRejection.ExecutionFee())
	eq(int64(0), orderAfterRejection.RefundedInput())
	eq(true, lo.GetOrder(orderID) != nil)
	eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(aliceAddr, orderID)))
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	eq(partialSnapshot.FilledInput(), orderAfterRejection.FilledInput())
	println("[EXPECTED] expired execution rejected; status", orderAfterRejection.Status(time.Now().Unix()), "still indexed:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "unrefunded input:", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	println("[RESULT] expired order retained fill", orderAfterRejection.FilledInput(), "remaining principal", orderAfterRejection.RemainingInput(), "owner refund", orderAfterRejection.RefundedInput(), "input escrow", foo.BalanceOf(lo.Address())-inputEscrowBefore)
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

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

// Output:
// [SCENARIO] Execution after expiry is rejected without progress or refund
// [INFO] before expiry: filled 400 gross output 398 fee 1 remaining 600
// [EXPECTED] expired execution rejected; status EXPIRED still indexed: 1 1 unrefunded input: 600
// [RESULT] expired order retained fill 400 remaining principal 600 owner refund 0 input escrow 600
