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
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/router"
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

var (
	admin           address
	alice           address
	keeperAddr      address
	outsider        address
	protocolFeeAddr address
)

func main(cur realm) {
	setup(cur)
	exerciseExecuteHalt(cur)
	exerciseWithdrawalHalt(cur)
	exerciseGlobalHalts(cur)
	exerciseDCAIsolation(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	admin = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	alice = testutils.TestAddress("limit-owner")
	keeperAddr = testutils.TestAddress("limit-executor")
	outsider = testutils.TestAddress("limit-outsider")
	protocolFeeAddr = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())

	h.RegisterName(admin, "admin")
	h.RegisterName(alice, "owner")
	h.RegisterName(keeperAddr, "keeper")
	h.RegisterName(outsider, "outsider")
	h.RegisterName(protocolFeeAddr, "ProtocolFee")

	testing.SetRealm(testing.NewUserRealm(admin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, keeperAddr)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, admin)
	h.CreatePool(0, cur, 500)
	lo.SetExecutionFeeRate(cross(cur), 15)
	router.SetSwapFee(cross(cur), 0)
	h.Eq(uint64(0), router.GetSwapFee())
	h.Fund(0, cur, fooPath, alice, 5_000_000_000)
	h.Fund(0, cur, barPath, alice, 5_000_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), maxApprove)

	println()
}

func exerciseExecuteHalt(cur realm) {
	println("[SCENARIO] 1. A Limit execute halt rejects new orders and keeper/admin fills but leaves owner cancellation available")
	h.PrintConfig()

	ownerInputBefore := foo.BalanceOf(alice)
	ownerOutputBefore := bar.BalanceOf(alice)
	executeHaltedID := h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)
	h.Eq(true, halt.IsHalted(halt.TargetLimit, halt.OperationExecute))
	h.Info("Limit execute halt blocks creation and fills while leaving cancellation available")
	h.Detail("execute halted", halt.IsHalted(halt.TargetLimit, halt.OperationExecute))

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	})
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))
	h.Eq(true, lo.GetOrder(2) == nil)

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.ExecuteOrder(cross(cur), executeHaltedID, 100, 500, "0")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(executeHaltedID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(executeHaltedID).FilledInput())
	h.Eq(int64(1000), lo.GetOrder(executeHaltedID).RemainingInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.ExecuteOrder(cross(cur), executeHaltedID, 100, 500, "0")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(executeHaltedID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(executeHaltedID).FilledInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(ownerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))
	h.Info("keeper and admin fill attempts left the open order unchanged")
	h.PrintOrder(executeHaltedID)
	h.PrintEscrow()

	testing.SetRealm(testing.NewUserRealm(alice))

	refund := h.Cancel(0, cur, executeHaltedID)
	h.Eq(int64(1000), refund)
	h.Eq(true, lo.GetOrder(executeHaltedID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(executeHaltedID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, executeHaltedID)))
	h.Eq(ownerInputBefore, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(ownerOutputBefore, bar.BalanceOf(alice))

	println()
}

func exerciseWithdrawalHalt(cur realm) {
	println("[SCENARIO] 2. A Limit withdrawal halt allows creation but blocks execution, cancellation, and cleanup")

	withdrawInputBefore := foo.BalanceOf(alice)
	withdrawOutputBefore := bar.BalanceOf(alice)
	withdrawHaltedID, withdrawCreatedID := createWithdrawalHaltOrders(cur, withdrawInputBefore)
	rejectWithdrawalHaltRefunds(cur, withdrawHaltedID, withdrawInputBefore, withdrawOutputBefore)
	gross, fee := fillAfterWithdrawalHalt(cur, withdrawHaltedID, withdrawInputBefore, withdrawOutputBefore)
	recoverWithdrawalHalt(cur, withdrawHaltedID, withdrawCreatedID, withdrawInputBefore, withdrawOutputBefore, gross, fee)

	println()
}

func createWithdrawalHaltOrders(cur realm, inputBefore int64) (uint64, uint64) {
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
	h.Eq(false, halt.IsHalted(halt.TargetLimit, halt.OperationExecute))
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawHaltedID := h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(inputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, true)
	h.Eq(true, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawCreatedID := h.Create(0, cur, fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Eq(uint64(withdrawHaltedID+1), withdrawCreatedID)
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawHaltedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawHaltedID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawCreatedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawCreatedID)))

	return withdrawHaltedID, withdrawCreatedID
}

func rejectWithdrawalHaltRefunds(cur realm, orderID uint64, inputBefore, outputBefore int64) {
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(orderID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(orderID).FilledInput())
	h.Eq(int64(0), lo.GetOrder(orderID).RefundedInput())
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(outputBefore, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID+1)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID+1)))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.CleanupExpiredOrders(cross(cur), 0, 10)
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(orderID).Status(time.Now().Unix()))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	for _, caller := range []address{keeperAddr, admin} {
		testing.SetRealm(testing.NewUserRealm(caller))
		h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
			lo.ExecuteOrder(cross(cur), orderID, 200, 500, "0")
		})
		h.Eq(plimit.OrderStatusOpen, lo.GetOrder(orderID).Status(time.Now().Unix()))
		h.Eq(int64(0), lo.GetOrder(orderID).FilledInput())
		h.Eq(int64(0), lo.GetOrder(orderID).RefundedInput())
		h.Eq(int64(1000), lo.GetOrder(orderID).RemainingInput())
		h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
		h.Eq(inputBefore-1100, foo.BalanceOf(alice))
		h.Eq(outputBefore, bar.BalanceOf(alice))
		h.Eq(2, lo.GetOrders().Size())
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
		h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID+1)))
		h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID+1)))
	}
	h.Info("withdrawal halt rejected owner cancellation, public cleanup, and keeper/admin execution")
	h.PrintOrder(orderID)
	h.PrintEscrow()
}

func fillAfterWithdrawalHalt(cur realm, orderID uint64, inputBefore, outputBefore int64) (int64, int64) {
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw))
	testing.SetRealm(testing.NewUserRealm(keeperAddr))

	keeperInput, keeperOutput := h.Execute(0, cur, orderID, 200, 500, "0")
	h.Eq(int64(200), keeperInput)
	h.Eq(int64(200), lo.GetOrder(orderID).FilledInput())
	h.Eq(int64(800), lo.GetOrder(orderID).RemainingInput())
	h.Eq(int64(900), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(outputBefore+keeperOutput, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID+1)))

	testing.SetRealm(testing.NewUserRealm(admin))

	adminInput, adminOutput := h.Execute(0, cur, orderID, 200, 500, "0")
	h.Eq(int64(200), adminInput)

	gross := keeperOutput + adminOutput
	fee := lo.GetOrder(orderID).ExecutionFee()
	h.Eq(int64(400), lo.GetOrder(orderID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(orderID).RemainingInput())
	h.Eq(int64(0), lo.GetOrder(orderID).RefundedInput())
	h.Eq(int64(700), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(outputBefore+gross-fee, bar.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID+1)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID+1)))

	h.Info("keeper and admin fills resumed after withdrawal recovery")

	return gross, fee
}

func recoverWithdrawalHalt(cur realm, haltedID, createdID uint64, inputBefore, outputBefore, gross, fee int64) {
	testing.SetRealm(testing.NewUserRealm(alice))

	createdRefund := h.Cancel(0, cur, createdID)
	h.Eq(int64(100), createdRefund)
	h.Eq(true, lo.GetOrder(createdID) == nil)
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(inputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(600), foo.BalanceOf(lo.Address()))
	h.Eq(int64(400), lo.GetOrder(haltedID).FilledInput())
	h.Eq(int64(600), lo.GetOrder(haltedID).RemainingInput())
	h.Eq(fee, lo.GetOrder(haltedID).ExecutionFee())
	h.Eq(outputBefore+gross-fee, bar.BalanceOf(alice))

	testing.SetRealm(testing.NewUserRealm(alice))

	remainingRefund := h.Cancel(0, cur, haltedID)
	h.Eq(int64(600), remainingRefund)
	h.Eq(true, lo.GetOrder(haltedID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(haltedID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, haltedID)))
	h.Eq(inputBefore-400, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(outputBefore+gross-fee, bar.BalanceOf(alice))
	h.Info("owner cancellations resumed after withdrawal recovery")
}

func exerciseGlobalHalts(cur realm) {
	println("[SCENARIO] 3. Global execute and withdrawal halts apply without an administrator bypass")

	inputBefore := foo.BalanceOf(alice)
	outputBefore := bar.BalanceOf(alice)
	expiringID, refundableID := createGlobalHaltOrders(cur, inputBefore)
	rejectGlobalExecuteOperations(cur, expiringID, refundableID, inputBefore, outputBefore)
	withdrawAllowedID := allowCreationDuringGlobalWithdrawalHalt(cur, expiringID, refundableID, inputBefore)
	expiringSnapshot := rejectGlobalWithdrawalOperations(cur, expiringID, withdrawAllowedID, inputBefore)
	recoverGlobalWithdrawalHalt(cur, expiringID, withdrawAllowedID, inputBefore, outputBefore, expiringSnapshot)

	println()
}

func createGlobalHaltOrders(cur realm, inputBefore int64) (uint64, uint64) {
	testing.SetRealm(testing.NewUserRealm(alice))

	expiringID := h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+300)
	refundableID := h.Create(0, cur, fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))

	return expiringID, refundableID
}

func rejectGlobalExecuteOperations(cur realm, expiringID, refundableID uint64, inputBefore, outputBefore int64) {
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, true)
	h.Eq(true, halt.IsHalted(halt.TargetAll, halt.OperationExecute))

	testing.SetRealm(testing.NewUserRealm(alice))

	refund := h.Cancel(0, cur, refundableID)
	h.Eq(int64(100), refund)
	h.Eq(true, lo.GetOrder(refundableID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(refundableID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, refundableID)))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(inputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(outputBefore, bar.BalanceOf(alice))

	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.CreateOrder(cross(cur), fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	})
	h.Eq(true, lo.GetOrder(refundableID+1) == nil)
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(inputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.ExecuteOrder(cross(cur), expiringID, 100, 500, "0")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).FilledInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1000, foo.BalanceOf(alice))
	h.Eq(outputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.ExecuteOrder(cross(cur), expiringID, 100, 500, "0")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).FilledInput())
	h.Eq(int64(1000), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1000, foo.BalanceOf(alice))
	h.Eq(outputBefore, bar.BalanceOf(alice))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Info("global execute halt blocks creation and execution but allows cancellation")
	h.Detail("new order absent", lo.GetOrder(refundableID+1) == nil)
	h.PrintOrder(expiringID)
	h.PrintEscrow()

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationExecute, false)
	h.Eq(false, halt.IsHalted(halt.TargetAll, halt.OperationExecute))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, true)
	h.Eq(true, halt.IsHalted(halt.TargetAll, halt.OperationWithdraw))
	testing.SkipHeights(61)
}

func allowCreationDuringGlobalWithdrawalHalt(cur realm, expiringID, refundableID uint64, inputBefore int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(alice))

	withdrawAllowedID := h.Create(0, cur, fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	h.Eq(refundableID+1, withdrawAllowedID)
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).FilledInput())
	h.Eq(int64(0), lo.GetOrder(expiringID).RefundedInput())
	h.Eq(int64(1000), lo.GetOrder(expiringID).RemainingInput())
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))
	h.Info("global withdrawal halt allows creation while expiry remains escrowed")
	h.PrintOrder(expiringID)

	return withdrawAllowedID
}

func rejectGlobalWithdrawalOperations(cur realm, expiringID, withdrawAllowedID uint64, inputBefore int64) plimit.Order {
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.CancelOrder(cross(cur), expiringID)
	})
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).RefundedInput())
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))

	testing.SetRealm(testing.NewUserRealm(outsider))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.CleanupExpiredOrders(cross(cur), 0, 10)
	})
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(expiringID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(expiringID).RefundedInput())
	h.Eq(int64(1000), lo.GetOrder(expiringID).RemainingInput())
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Eq(2, lo.GetOrders().Size())
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))

	testing.SetRealm(testing.NewUserRealm(admin))
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-022]", func() {
		lo.CleanupExpiredOrders(cross(cur), 0, 10)
	})

	expiringSnapshot := *lo.GetOrder(expiringID)
	h.Eq(plimit.OrderStatusExpired, expiringSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(0), expiringSnapshot.RefundedInput())
	h.Eq(int64(1000), expiringSnapshot.RemainingInput())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))
	h.Eq(int64(1100), foo.BalanceOf(lo.Address()))
	h.Eq(inputBefore-1100, foo.BalanceOf(alice))
	h.Info("global withdrawal halt blocks owner and public refunds")
	h.PrintOrder(expiringID)
	h.PrintEscrow()

	return expiringSnapshot
}

func recoverGlobalWithdrawalHalt(cur realm, expiringID, withdrawAllowedID uint64, inputBefore, outputBefore int64, expiringSnapshot plimit.Order) {
	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetAll, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetAll, halt.OperationWithdraw))
	testing.SetRealm(testing.NewUserRealm(outsider))

	expired, cursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(1, expired)
	h.Eq(uint64(0), cursor)
	h.Eq(int64(1000), expiringSnapshot.RemainingInput())
	h.Eq(int64(0), expiringSnapshot.RefundedInput())
	h.Eq(true, lo.GetOrder(expiringID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(expiringID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, expiringID)))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(withdrawAllowedID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, withdrawAllowedID)))
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	h.Eq(inputBefore-100, foo.BalanceOf(alice))
	h.Eq(int64(100), foo.BalanceOf(lo.Address()))
	h.Eq(outputBefore, bar.BalanceOf(alice))
	h.Info("global withdrawal recovery cleanup refunded the expired order")
	h.Detail("surviving order id", withdrawAllowedID)
	h.Detail("live global index", lo.GetOrders().Size())
	h.Detail("live owner index", lo.GetOrdersByOwner().Size())
	h.Detail("owner input change", foo.BalanceOf(alice)-inputBefore)

	testing.SetRealm(testing.NewUserRealm(alice))

	refund := h.Cancel(0, cur, withdrawAllowedID)
	h.Eq(int64(100), refund)
	h.Eq(true, lo.GetOrder(withdrawAllowedID) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(inputBefore, foo.BalanceOf(alice))
	h.Eq(int64(0), foo.BalanceOf(lo.Address()))
	h.Eq(outputBefore, bar.BalanceOf(alice))
}

func exerciseDCAIsolation(cur realm) {
	println("[SCENARIO] 4. Router and DCA halts do not stop Limit fills; Pool halt rejects them")

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, true)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationWithdraw, true)
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeRouter, true)
	h.Eq(true, protocolHalt.IsHaltedRouter())
	testing.SetRealm(testing.NewUserRealm(alice))
	inputBefore := foo.BalanceOf(alice)
	outputBefore := bar.BalanceOf(alice)
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	orderID := h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)
	h.Eq(inputBefore-1000, foo.BalanceOf(alice))
	h.Eq(int64(1000), foo.BalanceOf(lo.Address())-inputEscrowBefore)
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))

	testing.SetRealm(testing.NewUserRealm(keeperAddr))

	feeRate := lo.GetOrder(orderID).ExecutionFeeRate()
	in, out := h.Execute(0, cur, orderID, 1000, 500, "0")
	fee := h.FeeFor(out, feeRate)
	routerAddr := access.MustGetAddress(prbac.ROLE_ROUTER.String())

	h.Ok(fee > 0, "Limit full fill must accrue a nonzero execution fee")
	h.Eq(int64(1000), in)
	h.Eq(outputBefore+out-fee, bar.BalanceOf(alice))
	h.Eq(protocolFeeBefore+fee, bar.BalanceOf(protocolFeeAddr))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	h.Info("Limit full fill remained available during Router and DCA halts")
	h.Detail("Router halted", protocolHalt.IsHaltedRouter())
	h.Detail("DCA execute halted", halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Detail("DCA withdrawal halted", halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))

	testing.SetRealm(testing.NewUserRealm(admin))
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypePool, true)
	h.Eq(true, protocolHalt.IsHaltedPool())
	testing.SetRealm(testing.NewUserRealm(alice))
	poolHaltOwnerInputBefore := foo.BalanceOf(alice)
	poolHaltOwnerOutputBefore := bar.BalanceOf(alice)
	poolHaltInputEscrowBefore := foo.BalanceOf(lo.Address())
	poolHaltOrderID := h.Create(0, cur, fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	testing.SetRealm(testing.NewUserRealm(keeperAddr))
	h.Aborts(0, cur, "halted: pool", func() {
		lo.ExecuteOrder(cross(cur), poolHaltOrderID, 1000, 500, "0")
	})
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(poolHaltOrderID).Status(time.Now().Unix()))
	h.Eq(int64(0), lo.GetOrder(poolHaltOrderID).FilledInput())
	h.Eq(int64(1000), lo.GetOrder(poolHaltOrderID).RemainingInput())
	h.Eq(poolHaltOwnerInputBefore-1000, foo.BalanceOf(alice))
	h.Eq(poolHaltOwnerOutputBefore, bar.BalanceOf(alice))
	h.Eq(poolHaltInputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Info("Pool halt blocked the single-pool Limit fill")
	h.Detail("Pool halted", protocolHalt.IsHaltedPool())

	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), poolHaltOrderID))
	h.Eq(poolHaltOwnerInputBefore, foo.BalanceOf(alice))
	h.Eq(poolHaltInputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrder(poolHaltOrderID) == nil)

	testing.SetRealm(testing.NewUserRealm(admin))
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypePool, false)
	protocolHalt.SetOperationStatus(cross(cur), protocolHalt.OpTypeRouter, false)
	h.Eq(false, protocolHalt.IsHaltedPool())
	h.Eq(false, protocolHalt.IsHaltedRouter())

	cancelDuringDCAHalts(cur, routerAddr)
	cleanupDuringDCAHalts(cur, routerAddr)

	testing.SetRealm(testing.NewUserRealm(admin))
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationExecute, false)
	halt.SetHalted(cross(cur), halt.TargetDCA, halt.OperationWithdraw, false)
	h.Eq(false, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(false, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	h.Info("DCA halt targets cleared independently")
	h.Detail("DCA execute halted", halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Detail("DCA withdrawal halted", halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))

	println()
}

func cancelDuringDCAHalts(cur realm, routerAddr address) {
	testing.SetRealm(testing.NewUserRealm(alice))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))

	ownerBefore := foo.BalanceOf(alice)
	outputBefore := bar.BalanceOf(alice)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	outputEscrowBefore := bar.BalanceOf(lo.Address())
	protocolFeeBefore := bar.BalanceOf(protocolFeeAddr)
	orderID := h.Create(0, cur, fooPath, barPath, 100, 90, 0, time.Now().Unix()+3600)
	ownerAfterCreate := foo.BalanceOf(alice)
	ownerAllowanceAfterCreate := foo.Allowance(alice, lo.Address())
	h.Eq(plimit.OrderStatusOpen, lo.GetOrder(orderID).Status(time.Now().Unix()))
	h.Eq(ownerBefore-100, ownerAfterCreate)
	h.Eq(inputEscrowBefore+100, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))

	refund := h.Cancel(0, cur, orderID)
	h.Eq(int64(100), refund)
	h.Eq(refund, foo.BalanceOf(alice)-ownerAfterCreate)
	h.Eq(ownerBefore, foo.BalanceOf(alice))
	h.Eq(outputBefore, bar.BalanceOf(alice))
	h.Eq(inputEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeBefore, bar.BalanceOf(protocolFeeAddr))
	h.Eq(ownerAllowanceAfterCreate, foo.Allowance(alice, lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	h.Info("Limit owner cancellation remained available during DCA withdrawal halt")
}

func cleanupDuringDCAHalts(cur realm, routerAddr address) {
	testing.SetRealm(testing.NewUserRealm(alice))
	ownerBeforeCreate := foo.BalanceOf(alice)
	outputBeforeCreate := bar.BalanceOf(alice)
	inputEscrowBeforeCreate := foo.BalanceOf(lo.Address())
	outputEscrowBeforeCreate := bar.BalanceOf(lo.Address())
	protocolFeeBeforeCreate := bar.BalanceOf(protocolFeeAddr)
	orderID := h.Create(0, cur, fooPath, barPath, 200, 180, 0, time.Now().Unix()+300)
	ownerAfterCreate := foo.BalanceOf(alice)
	ownerAllowanceAfterCreate := foo.Allowance(alice, lo.Address())
	expiredSnapshot := *lo.GetOrder(orderID)
	h.Eq(plimit.OrderStatusOpen, expiredSnapshot.Status(time.Now().Unix()))
	h.Eq(ownerBeforeCreate-200, ownerAfterCreate)
	h.Eq(inputEscrowBeforeCreate+200, foo.BalanceOf(lo.Address()))
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))

	testing.SkipHeights(61)
	h.Eq(plimit.OrderStatusExpired, expiredSnapshot.Status(time.Now().Unix()))
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(orderID).Status(time.Now().Unix()))
	h.Eq(int64(200), expiredSnapshot.RemainingInput())
	h.Eq(int64(0), expiredSnapshot.RefundedInput())
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))

	testing.SetRealm(testing.NewUserRealm(outsider))

	refunds, cursor := h.Cleanup(0, cur, 0, 10)
	h.Eq(1, refunds)
	h.Eq(uint64(0), cursor)
	h.Eq(int64(200), foo.BalanceOf(alice)-ownerAfterCreate)
	h.Eq(ownerBeforeCreate, foo.BalanceOf(alice))
	h.Eq(outputBeforeCreate, bar.BalanceOf(alice))
	h.Eq(inputEscrowBeforeCreate, foo.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBeforeCreate, bar.BalanceOf(lo.Address()))
	h.Eq(protocolFeeBeforeCreate, bar.BalanceOf(protocolFeeAddr))
	h.Eq(ownerAllowanceAfterCreate, foo.Allowance(alice, lo.Address()))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(fooPath))
	h.Eq(int64(0), lo.GetPendingExecutionFeeAmount(barPath))
	h.Eq(int64(0), foo.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), routerAddr))
	h.Eq(int64(0), bar.Allowance(lo.Address(), protocolFeeAddr))
	h.Eq(true, lo.GetOrder(orderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(orderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(alice, orderID)))
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Eq(plimit.OrderStatusExpired, expiredSnapshot.Status(time.Now().Unix()))
	h.Eq(int64(200), expiredSnapshot.RemainingInput())
	h.Eq(int64(0), expiredSnapshot.RefundedInput())
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationExecute))
	h.Eq(true, halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw))
	h.Info("Public cleanup refunded the expired Limit order during DCA withdrawal halt")
}

// Output:
//
// [SCENARIO] 1. A Limit execute halt rejects new orders and keeper/admin fills but leaves owner cancellation available
// [INFO] Limit configuration
//     fees    : execution fee 15 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Limit execute halt blocks creation and fills while leaving cancellation available
//     execute halted: true
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [INFO] keeper and admin fill attempts left the open order unchanged
//     order   : #1 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #1 by owner
//     refund  : 1000 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #1 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. A Limit withdrawal halt allows creation but blocks execution, cancellation, and cleanup
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from owner
//     order   : #3 by owner, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [INFO] withdrawal halt rejected owner cancellation, public cleanup, and keeper/admin execution
//     order   : #2 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #2 by keeper
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 0 BAR
//     owner   : paid 198 BAR to owner, input refund 0 FOO
//     total   : filled 200 FOO, pool output 198 BAR, execution fee 0 BAR, remaining 800 FOO
//     order   : #2 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 200 FOO, refunded 0 FOO, remaining 800 FOO
//     output  : gross 198 BAR, execution fee 0 BAR, owner net 198 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 900 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #2 by admin
//     input   : cap 200 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 200 FOO, pool output 198 BAR, execution fee 0 BAR
//     owner   : paid 198 BAR to owner, input refund 0 FOO
//     total   : filled 400 FOO, pool output 396 BAR, execution fee 0 BAR, remaining 600 FOO
//     order   : #2 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 400 FOO, refunded 0 FOO, remaining 600 FOO
//     output  : gross 396 BAR, execution fee 0 BAR, owner net 396 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 700 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] keeper and admin fills resumed after withdrawal recovery
// [INFO] CancelOrder #3 by owner
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #3 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 600 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #2 by owner
//     refund  : 600 FOO
//     settled : previously filled 400 FOO, gross 396 BAR, execution fee 0 BAR
//     order   : #2 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] owner cancellations resumed after withdrawal recovery
//
// [SCENARIO] 3. Global execute and withdrawal halts apply without an administrator bypass
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #4 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from owner
//     order   : #5 by owner, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571490
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #5 by owner
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #5 removed
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [INFO] global execute halt blocks creation and execution but allows cancellation
//     new order absent: true
//     order   : #4 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from owner
//     order   : #6 by owner, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571795
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] global withdrawal halt allows creation while expiry remains escrowed
//     order   : #4 by owner, FOO -> BAR, EXPIRED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-022]"
// [INFO] global withdrawal halt blocks owner and public refunds
//     order   : #4 by owner, FOO -> BAR, EXPIRED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568190
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 2 global, 2 owner entries
//     escrow  : 1100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #0, requested 10 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 1 global, 1 owner entries
//     escrow  : 100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] global withdrawal recovery cleanup refunded the expired order
//     surviving order id: 6
//     live global index: 1
//     live owner index: 1
//     owner input change: -100
// [INFO] CancelOrder #6 by owner
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #6 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 4. Router and DCA halts do not stop Limit fills; Pool halt rejects them
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #7 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571795
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder #7 by keeper
//     input   : cap 1000 FOO, route gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500, sqrt price limit 0
//     fill    : sold 1000 FOO, pool output 998 BAR, execution fee 1 BAR
//     owner   : paid 997 BAR to owner, input refund 0 FOO
//     total   : filled 1000 FOO, pool output 998 BAR, execution fee 1 BAR, remaining 0 FOO
//     order   : #7 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Limit full fill remained available during Router and DCA halts
//     Router halted: true
//     DCA execute halted: true
//     DCA withdrawal halted: true
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 1000 FOO, minimum output 900 BAR
//     debited : 1000 FOO from owner
//     order   : #8 by owner, FOO -> BAR, OPEN
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571795
//     settled : filled 0 FOO, refunded 0 FOO, remaining 1000 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 1000 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [EXPECT] reverted with "halted: pool"
// [INFO] Pool halt blocked the single-pool Limit fill
//     Pool halted: true
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 100 FOO, minimum output 90 BAR
//     debited : 100 FOO from owner
//     order   : #9 by owner, FOO -> BAR, OPEN
//     terms   : 100 FOO for 90 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234571795
//     settled : filled 0 FOO, refunded 0 FOO, remaining 100 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 100 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CancelOrder #9 by owner
//     refund  : 100 FOO
//     settled : previously filled 0 FOO, gross 0 BAR, execution fee 0 BAR
//     order   : #9 removed
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Limit owner cancellation remained available during DCA withdrawal halt
// [INFO] CreateOrder by owner
//     input   : FOO -> BAR, deposit 200 FOO, minimum output 180 BAR
//     debited : 200 FOO from owner
//     order   : #10 by owner, FOO -> BAR, OPEN
//     terms   : 200 FOO for 180 BAR, slippage 0 bps, execution fee 15 bps, expires at 1234568495
//     settled : filled 0 FOO, refunded 0 FOO, remaining 200 FOO
//     output  : gross 0 BAR, execution fee 0 BAR, owner net 0 BAR
//     indexes : 1 global, 1 owner entries
//     escrow  : 200 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] CleanupExpiredOrders by outsider
//     input   : after order #0, requested 10 orders
//     result  : 1 orders refunded, next cursor 0
//     indexes : 0 global, 0 owner entries
//     escrow  : 0 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] Public cleanup refunded the expired Limit order during DCA withdrawal halt
// [INFO] DCA halt targets cleared independently
//     DCA execute halted: false
//     DCA withdrawal halted: false
//
// [SCENARIO] done
