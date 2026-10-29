// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	bar "gno.land/r/onbloc/bar"
	foo "gno.land/r/onbloc/foo"
)

const (
	fooPath    = "gno.land/r/onbloc/foo.FOO"
	barPath    = "gno.land/r/onbloc/bar.BAR"
	maxApprove = 9223372036854775806
)

func main(cur realm) {
	admin := access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice := testutils.TestAddress("expiry-alice")
	keeperAddr := testutils.TestAddress("expiry-keeper")
	cleaner := testutils.TestAddress("expiry-cleaner")
	protocolFeeAddr := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	routePath := fooPath + ":" + barPath + ":500"

	// Fixture calls run in the actor selected by this filetest main frame.
	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	lo.SetExecutionFeeRate(cross(cur), 50)
	h.PrintConfig()
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, fooPath, alice, 5_000_000_000)
	h.Fund(0, cur, barPath, alice, 5_000_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), maxApprove)

	aliceFooBefore := foo.BalanceOf(alice)
	aliceBarBefore := bar.BalanceOf(alice)
	protocolFeeBarBefore := bar.BalanceOf(protocolFeeAddr)
	keeperBarBefore := bar.BalanceOf(keeperAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())

	println("[SCENARIO] 1. Alice creates a 1000 FOO order and the keeper partially fills 400 before expiry")

	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+600)

	h.Eq(aliceFooBefore-1000, foo.BalanceOf(alice))
	h.Eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(int64(50), lo.GetOrder(orderID).ExecutionFeeRate())
	h.PrintOrder(orderID)

	testing.SetRealm(testing.NewUserRealm(keeperAddr))

	actualInput, grossOutput := lo.ExecuteOrder(cross(cur), orderID, 400, routePath, "100")
	fee := h.FeeFor(grossOutput, lo.GetOrder(orderID).ExecutionFeeRate())
	h.Eq(int64(400), actualInput)
	h.Ok(fee > 0, "partial execution must accrue a positive execution fee")
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(alice))
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(alice))
	h.Eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBarBefore+fee, "protocol_fee must receive the Limit execution fee")
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))

	partialSnapshot := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partialSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(400), partialSnapshot.FilledInput())
	h.Eq(int64(600), partialSnapshot.RemainingInput())
	h.Eq(grossOutput, partialSnapshot.GrossOutput())
	h.Eq(fee, partialSnapshot.ExecutionFee())
	h.Eq(int64(0), partialSnapshot.RefundedInput())
	h.Info("partial fill before expiry", "id", orderID, "input", actualInput, "grossOutput", grossOutput,
		"fee", fee, "ownerNet", bar.BalanceOf(alice)-aliceBarBefore, "remaining", partialSnapshot.RemainingInput())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 2. Expiry rejects another fill without changing the partial fill, fee, custody, or indexes")
	testing.SkipHeights(121)
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(orderID).Status(time.Now().Unix()))

	protocolFeeAfterPartial := bar.BalanceOf(protocolFeeAddr)

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrder(cross(cur), orderID, 100, routePath, "100")
	})

	orderAfterRejection := lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusExpired, orderAfterRejection.Status(time.Now().Unix()))
	h.Eq(int64(400), orderAfterRejection.FilledInput())
	h.Eq(int64(600), orderAfterRejection.RemainingInput())
	h.Eq(grossOutput, orderAfterRejection.GrossOutput())
	h.Eq(fee, orderAfterRejection.ExecutionFee())
	h.Eq(int64(0), orderAfterRejection.RefundedInput())
	h.Eq(true, lo.GetOrder(orderID) != nil)
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(aliceFooBefore-1000, foo.BalanceOf(alice))
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(alice))
	h.Eq(inputEscrowBefore+600, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeAfterPartial, bar.BalanceOf(protocolFeeAddr))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(partialSnapshot.FilledInput(), orderAfterRejection.FilledInput())
	h.Info("expired fill rejected without settlement effects", "id", orderID,
		"filled", orderAfterRejection.FilledInput(), "remaining", orderAfterRejection.RemainingInput(),
		"refunded", orderAfterRejection.RefundedInput(), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size(), "inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.PrintOrder(orderID)
	h.PrintEscrow()

	println("[SCENARIO] 3. Cleanup refunds the remaining 600 FOO once and deletes both order indexes")
	testing.SetRealm(testing.NewUserRealm(cleaner))

	expiredCount, cursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(1, expiredCount)
	h.Eq(uint64(0), cursor)
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(int64(400), partialSnapshot.FilledInput())
	h.Eq(int64(0), partialSnapshot.RefundedInput())
	h.Eq(int64(600), partialSnapshot.RemainingInput())
	h.Eq(aliceFooBefore-400, foo.BalanceOf(alice))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(alice))
	h.Ok(bar.BalanceOf(protocolFeeAddr) >= protocolFeeBarBefore+fee, "cleanup must retain the expired order's execution fee at ProtocolFee")
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.PrintOrder(orderID)
	h.PrintEscrow()

	postCleanupAliceFoo := foo.BalanceOf(alice)
	postCleanupInputEscrow := foo.BalanceOf(lo.Address())
	postCleanupProtocolFee := bar.BalanceOf(protocolFeeAddr)

	testing.SetRealm(testing.NewUserRealm(cleaner))

	duplicateCount, duplicateCursor := lo.CleanupExpiredOrders(cross(cur), 0, 10)
	h.Eq(0, duplicateCount)
	h.Eq(uint64(0), duplicateCursor)
	h.Eq(postCleanupAliceFoo, foo.BalanceOf(alice))
	h.Eq(postCleanupInputEscrow, foo.BalanceOf(lo.Address()))
	h.Eq(postCleanupProtocolFee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(aliceBarBefore+grossOutput-fee, bar.BalanceOf(alice))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(keeperBarBefore, bar.BalanceOf(keeperAddr))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("expired cleanup", "id", orderID, "refunded", partialSnapshot.RemainingInput(),
		"ownerInputDebit", aliceFooBefore-foo.BalanceOf(alice), "globalIndex", lo.GetOrders().Size(),
		"ownerIndex", lo.GetOrdersByOwner().Size(), "inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.PrintOrder(orderID)
	h.PrintEscrow()
	h.Info("repeated cleanup", "ordersRefunded", duplicateCount, "ownerInputDelta", foo.BalanceOf(alice)-aliceFooBefore,
		"inputEscrowDelta", foo.BalanceOf(lo.Address())-inputEscrowBefore)
}

// Output:
// [INFO] config executionFeeRate=50 minMakingAmount=100 dustThreshold=100 minOrderDuration=300 maxOrderDuration=2592000 maxCleanupBatchSize=100
// [SCENARIO] 1. Alice creates a 1000 FOO order and the keeper partially fills 400 before expiry
// [INFO] order id=1 owner=g1v4u8q6tj0ykkzmrfvdj47h6lta047h6l0rtnq6 pair=FOO>BAR status=OPEN making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234568490 filled=0 refunded=0 remaining=1000 gross=0 executionFee=0 ownerNet=0 globalIndex=1 ownerIndex=1
// [INFO] partial fill before expiry id=1 input=400 grossOutput=398 fee=1 ownerNet=397 remaining=600
// [INFO] order id=1 owner=g1v4u8q6tj0ykkzmrfvdj47h6lta047h6l0rtnq6 pair=FOO>BAR status=PARTIALLY_FILLED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234568490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 2. Expiry rejects another fill without changing the partial fill, fee, custody, or indexes
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-012]"
// [INFO] expired fill rejected without settlement effects id=1 filled=400 remaining=600 refunded=0 globalIndex=1 ownerIndex=1 inputEscrowDelta=600
// [INFO] order id=1 owner=g1v4u8q6tj0ykkzmrfvdj47h6lta047h6l0rtnq6 pair=FOO>BAR status=EXPIRED making=1000 taking=900 slippageBps=0 executionFeeRate=50 expiresAt=1234568490 filled=400 refunded=0 remaining=600 gross=398 executionFee=1 ownerNet=397 globalIndex=1 ownerIndex=1
// [INFO] escrow FOO=600 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [SCENARIO] 3. Cleanup refunds the remaining 600 FOO once and deletes both order indexes
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] expired cleanup id=1 refunded=600 ownerInputDebit=400 globalIndex=0 ownerIndex=0 inputEscrowDelta=0
// [INFO] order id=1 status=removed globalIndex=0 ownerIndex=0
// [INFO] escrow FOO=0 BAR=0 pendingFeeFOO=0 pendingFeeBAR=0
// [INFO] repeated cleanup ordersRefunded=0 ownerInputDelta=-400 inputEscrowDelta=0
