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
	adminAddr, _        = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm          = testing.NewUserRealm(adminAddr)
	poolAddr, _         = access.GetAddress(prbac.ROLE_POOL.String())
	aliceAddr           = testutils.TestAddress("alice")
	aliceRealm          = testing.NewUserRealm(aliceAddr)
	bobAddr             = testutils.TestAddress("bob")
	bobRealm            = testing.NewUserRealm(bobAddr)
	keeperAddr          = testutils.TestAddress("keeper")
	keeperRealm         = testing.NewUserRealm(keeperAddr)
	devopsAddr          = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	feeRecipientOneAddr = testutils.TestAddress("fee-recipient-one")
	feeRecipientTwoAddr = testutils.TestAddress("fee-recipient-two")
	fooPath             = "gno.land/r/onbloc/foo.FOO"
	barPath             = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	setupPoolAndLiquidity(cur)
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	aliceBarBefore := bar.BalanceOf(aliceAddr)
	devopsBarBefore := bar.BalanceOf(devopsAddr)
	feeRecipientOneBarBefore := bar.BalanceOf(feeRecipientOneAddr)
	feeRecipientTwoBarBefore := bar.BalanceOf(feeRecipientTwoAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	escrowBefore := foo.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(
		cross(cur), fooPath, barPath,
		1000, 900, 0, time.Now().Unix()+3600,
	)

	eq(uint64(1), orderID)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+1000, foo.BalanceOf(lo.Address()))
	createdOrder := lo.GetOrder(orderID)
	eq(int64(1000), createdOrder.AmountIn())
	eq(int64(900), createdOrder.MinAmountOut())
	eq(int64(0), createdOrder.SlippageBps())
	eq(fooPath, createdOrder.TokenIn())
	eq(barPath, createdOrder.TokenOut())
	eq(int64(50), createdOrder.FeeBps())
	eq(plimit.OrderStatusActive, createdOrder.Status())
	eq(true, createdOrder.IsActive(time.Now().Unix()))
	orderSnapshot := *createdOrder
	createdOrder.SetStatus(plimit.OrderStatusCancelled)
	eq(orderSnapshot, *lo.GetOrder(orderID))

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	returnedConfig.SetFeeRecipient(feeRecipientOneAddr)
	returnedConfig.SetExecutionFeeBps(returnedConfig.ExecutionFeeBps() + 1)
	eq(configSnapshot, *lo.GetConfig())
	eq(devopsAddr, lo.GetConfig().FeeRecipient())

	testing.SetRealm(bobRealm)
	aborts(cur, "", func() {
		lo.SetFeeRecipient(cross(cur), feeRecipientOneAddr)
	})
	eq(devopsAddr, lo.GetConfig().FeeRecipient())
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-017]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+1000, foo.BalanceOf(lo.Address()))

	testing.SetRealm(adminRealm)
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetFeeRecipient(cross(cur), address(""))
	})
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-021]", func() {
		lo.SetFeeRecipient(cross(cur), address("g1invalid"))
	})
	eq(devopsAddr, lo.GetConfig().FeeRecipient())
	lo.SetFeeRecipient(cross(cur), feeRecipientOneAddr)
	eq(feeRecipientOneAddr, lo.GetConfig().FeeRecipient())

	testing.SetRealm(keeperRealm)
	routeArr := fooPath + ":" + barPath + ":500"
	firstInput, firstOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routeArr, "100")
	eq(int64(400), firstInput)
	firstFee := feeFor(firstOutput, 50)
	if firstFee <= 0 {
		panic("first partial fill must produce a fee")
	}
	eq(aliceBarBefore+firstOutput-firstFee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	eq(feeRecipientOneBarBefore+firstFee, bar.BalanceOf(feeRecipientOneAddr))
	eq(feeRecipientTwoBarBefore, bar.BalanceOf(feeRecipientTwoAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+600, foo.BalanceOf(lo.Address()))

	testing.SetRealm(adminRealm)
	lo.SetFeeRecipient(cross(cur), feeRecipientTwoAddr)
	eq(feeRecipientTwoAddr, lo.GetConfig().FeeRecipient())
	eq(int64(50), lo.GetOrder(orderID).FeeBps())

	testing.SetRealm(keeperRealm)
	secondInput, secondOutput := lo.ExecuteOrder(cross(cur), orderID, 300, routeArr, "100")
	eq(int64(300), secondInput)
	totalOutput := firstOutput + secondOutput
	totalFee := feeFor(totalOutput, 50)
	secondFee := totalFee - firstFee
	if secondFee <= 0 {
		panic("second partial fill must produce a fee")
	}
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	eq(feeRecipientOneBarBefore+firstFee, bar.BalanceOf(feeRecipientOneAddr))
	eq(feeRecipientTwoBarBefore+secondFee, bar.BalanceOf(feeRecipientTwoAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(escrowBefore+300, foo.BalanceOf(lo.Address()))

	testing.SetRealm(aliceRealm)
	refundIn := lo.CancelOrder(cross(cur), orderID)
	eq(int64(300), refundIn)
	eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	eq(escrowBefore, foo.BalanceOf(lo.Address()))
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	eq(feeRecipientOneBarBefore+firstFee, bar.BalanceOf(feeRecipientOneAddr))
	eq(feeRecipientTwoBarBefore+secondFee, bar.BalanceOf(feeRecipientTwoAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	order := lo.GetOrder(orderID)
	eq(plimit.OrderStatusCancelled, order.Status())
	eq(int64(700), order.FilledInput())
	eq(int64(300), order.RefundedInput())
	eq(int64(0), order.RemainingInput())
	eq(totalOutput, order.GrossOutput())
	eq(totalFee, order.ExecutionFee())
	ownerOrders := lo.GetOrdersByOwner()
	eq(orderID, ownerOrders.Get(plimit.OwnerOrderKey(aliceAddr, orderID)).(uint64))
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-019]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(aliceFooBefore-700, foo.BalanceOf(aliceAddr))
	eq(aliceBarBefore+totalOutput-totalFee, bar.BalanceOf(aliceAddr))
	eq(devopsBarBefore, bar.BalanceOf(devopsAddr))
	eq(feeRecipientOneBarBefore+firstFee, bar.BalanceOf(feeRecipientOneAddr))
	eq(feeRecipientTwoBarBefore+secondFee, bar.BalanceOf(feeRecipientTwoAddr))
	eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
}

func feeFor(cumulativeOutput int64, feeBps int64) int64 {
	return cumulativeOutput * feeBps / 10000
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
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee500,
		-10000,
		10000,
		"1000000",
		"1000000",
		"0",
		"0",
		time.Now().Unix()+3600,
		aliceAddr,
		"",
	)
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
