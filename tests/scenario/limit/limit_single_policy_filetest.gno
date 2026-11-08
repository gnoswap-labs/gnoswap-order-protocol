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

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500      uint32 = 500
	maxApprove  int64  = 9223372036854775806
	orderInput  int64  = 1_000
	orderOutput int64  = 900
	fillInput   int64  = 100
	fooPath            = "gno.land/r/onbloc/foo.FOO"
	barPath            = "gno.land/r/onbloc/bar.BAR"
	route              = fooPath + ":" + barPath + ":500"
	wrongRoute         = barPath + ":" + fooPath + ":500"
	multiRoute         = fooPath + ":" + barPath + ":500*POOL*" + barPath + ":" + fooPath + ":500"
)

var (
	adminAddr    = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	ownerAddr    = testutils.TestAddress("ls-policy-owner")
	ownerRealm   = testing.NewUserRealm(ownerAddr)
	defaultAddr  = testutils.TestAddress("ls-policy-default")
	defaultRealm = testing.NewUserRealm(defaultAddr)
	backupAddr   = testutils.TestAddress("ls-policy-backup")
	backupRealm  = testing.NewUserRealm(backupAddr)
)

func main(cur realm) {
	setup(cur)

	now := time.Now().Unix()
	defaultID := createOrder(cur, now+3600)
	backupID := createOrder(cur, now+3600)
	regularID := createOrder(cur, now+3600)
	unauthorizedID := createOrder(cur, now+3600)
	guardID := createOrder(cur, now+3600)
	multiRouteID := createOrder(cur, now+3600)
	expiredID := createOrder(cur, now+600)
	exerciseRoles(cur, defaultID, backupID, regularID)
	rejectUnauthorized(cur, unauthorizedID)
	rejectHalted(cur, guardID)
	rejectAmounts(cur, guardID)
	rejectExpired(cur, expiredID)
	rejectRoutes(cur, guardID, multiRouteID)
	println("[SCENARIO] done")
}

func setup(cur realm) {
	h.RegisterName(adminAddr, "admin")
	h.RegisterName(ownerAddr, "owner")
	h.RegisterName(defaultAddr, "default keeper")
	h.RegisterName(backupAddr, "backup keeper")

	testing.SetRealm(adminRealm)
	h.CreatePool(0, cur, fee500)
	h.Fund(0, cur, fooPath, ownerAddr, 5_000_000_000)
	h.Fund(0, cur, barPath, ownerAddr, 5_000_000_000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, defaultAddr)
	lo.SetExecutionFeeRate(cross(cur), 0)
	router.SetSwapFee(cross(cur), 0)

	testing.SetRealm(ownerRealm)
	h.Mint(0, cur, fee500, "10000000")
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bar.Approve(cross(cur), lo.Address(), maxApprove)

	h.PrintConfig()
}

func createOrder(cur realm, expiresAt int64) uint64 {
	return lo.CreateOrder(cross(cur), fooPath, barPath, orderInput, orderOutput, 0, expiresAt)
}

func exerciseRoles(cur realm, defaultID, backupID, regularID uint64) {
	println("[SCENARIO] 1. Single-hop role remapping stays separate from ExecuteOrder")
	testing.SetRealm(defaultRealm)

	beforeDefault := lo.GetOrder(defaultID)
	h.Eq(plimit.OrderStatusOpen, beforeDefault.Status(time.Now().Unix()))

	ownerBarBefore := bar.BalanceOf(ownerAddr)
	actualInput, routerNet := lo.ExecuteOrderSingle(cross(cur), defaultID, fillInput, route, "0")
	h.Eq(fillInput, actualInput)
	h.Ok(routerNet > 0, "default Limit keeper must receive a successful single-hop fill")
	h.Eq(ownerBarBefore+routerNet, bar.BalanceOf(ownerAddr))

	partial := lo.GetOrder(defaultID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partial.Status(time.Now().Unix()))
	h.Eq(fillInput, partial.FilledInput())
	h.Eq(orderInput-fillInput, partial.RemainingInput())
	h.Eq(routerNet, partial.GrossOutput())
	h.Eq(int64(0), partial.ExecutionFee())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(defaultID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, defaultID)))
	logFill("ExecuteOrderSingle by default keeper", actualInput, routerNet, ownerAddr)
	h.PrintOrder(defaultID)
	h.PrintEscrow()

	testing.SetRealm(adminRealm)

	backupRole := keeper.AddRole(cross(cur), "LIMIT_BACKUP_KEEPER")
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, backupRole)
	keeper.GrantRole(cross(cur), backupRole, backupAddr)

	testing.SetRealm(backupRealm)

	beforeBackup := lo.GetOrder(backupID)
	h.Eq(plimit.OrderStatusOpen, beforeBackup.Status(time.Now().Unix()))

	ownerBarBefore = bar.BalanceOf(ownerAddr)
	backupInput, backupNet := lo.ExecuteOrderSingle(cross(cur), backupID, fillInput, route, "0")
	h.Eq(fillInput, backupInput)
	h.Ok(backupNet > 0, "remapped single-hop role must execute the order")
	h.Eq(ownerBarBefore+backupNet, bar.BalanceOf(ownerAddr))

	partial = lo.GetOrder(backupID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partial.Status(time.Now().Unix()))
	h.Eq(fillInput, partial.FilledInput())
	h.Eq(orderInput-fillInput, partial.RemainingInput())
	h.Eq(backupNet, partial.GrossOutput())
	h.Eq(int64(0), partial.ExecutionFee())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(backupID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, backupID)))
	logFill("ExecuteOrderSingle by backup keeper", backupInput, backupNet, ownerAddr)
	h.PrintOrder(backupID)
	h.PrintEscrow()

	testing.SetRealm(defaultRealm)

	beforeRegular := lo.GetOrder(regularID)
	h.Eq(plimit.OrderStatusOpen, beforeRegular.Status(time.Now().Unix()))

	ownerBarBefore = bar.BalanceOf(ownerAddr)
	regularInput, regularNet := lo.ExecuteOrder(cross(cur), regularID, fillInput, route, "100")
	h.Eq(fillInput, regularInput)
	h.Ok(regularNet > 0, "remapping ExecuteOrderSingle must not change ExecuteOrder authorization")
	h.Eq(ownerBarBefore+regularNet, bar.BalanceOf(ownerAddr))

	partial = lo.GetOrder(regularID)
	h.Eq(plimit.OrderStatusPartiallyFilled, partial.Status(time.Now().Unix()))
	h.Eq(fillInput, partial.FilledInput())
	h.Eq(orderInput-fillInput, partial.RemainingInput())
	h.Eq(regularNet, partial.GrossOutput())
	h.Eq(int64(0), partial.ExecutionFee())
	h.Eq(true, lo.GetOrders().Has(plimit.OrderKey(regularID)))
	h.Eq(true, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(ownerAddr, regularID)))
	logFill("ExecuteOrder remains available to default keeper", regularInput, regularNet, ownerAddr)
	h.PrintOrder(regularID)
	h.PrintEscrow()
	println()
}

func rejectUnauthorized(cur realm, orderID uint64) {
	println("[SCENARIO] 2. A caller outside the mapped role cannot execute")
	testing.SetRealm(defaultRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, fillInput, route, "0")
	})
}

func rejectHalted(cur realm, orderID uint64) {
	println("[SCENARIO] 3. Halt blocks the mapped single-hop executor")
	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)

	testing.SetRealm(backupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, fillInput, route, "0")
	})

	testing.SetRealm(adminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
}

func rejectAmounts(cur realm, orderID uint64) {
	println("[SCENARIO] 4. Zero and over-remaining input are rejected")
	testing.SetRealm(backupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, 0, route, "0")
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, orderInput+1, route, "0")
	})
}

func rejectExpired(cur realm, orderID uint64) {
	println("[SCENARIO] 5. Expired orders cannot be executed")
	testing.SkipHeights(601)
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(orderID).Status(time.Now().Unix()))

	testing.SetRealm(backupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrderSingle(cross(cur), orderID, fillInput, route, "0")
	})
}

func rejectRoutes(cur realm, guardID, multiRouteID uint64) {
	println("[SCENARIO] 6. Route must match the order and stay single-hop")
	testing.SetRealm(backupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ROUTER-014]", func() {
		lo.ExecuteOrderSingle(cross(cur), guardID, fillInput, wrongRoute, "0")
	})
	h.Aborts(0, cur, "[GNOSWAP-ROUTER-004]", func() {
		lo.ExecuteOrderSingle(cross(cur), multiRouteID, fillInput, multiRoute, "0")
	})
}

func logFill(action string, input, routerNet int64, owner address) {
	h.Info(action)
	h.Detail("actual", h.Amount(input, fooPath))
	h.Detail("router net", h.Amount(routerNet, barPath))
	h.Detail("order fee", h.Amount(int64(0), barPath))
	h.Detail("owner payout", h.Amount(routerNet, barPath)+" to "+h.Name(owner))
}

// Output:
// [INFO] Limit configuration
//     fees    : execution fee 0 bps
//     amounts : minimum input 100 raw units
//     expiry  : duration 300-2678400s
//     cleanup : at most 100 orders examined per page
// [SCENARIO] 1. Single-hop role remapping stays separate from ExecuteOrder
// [INFO] ExecuteOrderSingle by default keeper
//     actual  : 100 FOO
//     router net: 98 BAR
//     order fee: 0 BAR
//     owner payout: 98 BAR to owner
//     order   : #1 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 0 bps, expires at 1234571490
//     settled : filled 100 FOO, refunded 0 FOO, remaining 900 FOO
//     output  : gross 98 BAR, execution fee 0 BAR, owner net 98 BAR
//     indexes : 7 global, 7 owner entries
//     escrow  : 6900 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrderSingle by backup keeper
//     actual  : 100 FOO
//     router net: 98 BAR
//     order fee: 0 BAR
//     owner payout: 98 BAR to owner
//     order   : #2 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 0 bps, expires at 1234571490
//     settled : filled 100 FOO, refunded 0 FOO, remaining 900 FOO
//     output  : gross 98 BAR, execution fee 0 BAR, owner net 98 BAR
//     indexes : 7 global, 7 owner entries
//     escrow  : 6800 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
// [INFO] ExecuteOrder remains available to default keeper
//     actual  : 100 FOO
//     router net: 98 BAR
//     order fee: 0 BAR
//     owner payout: 98 BAR to owner
//     order   : #3 by owner, FOO -> BAR, PARTIALLY_FILLED
//     terms   : 1000 FOO for 900 BAR, slippage 0 bps, execution fee 0 bps, expires at 1234571490
//     settled : filled 100 FOO, refunded 0 FOO, remaining 900 FOO
//     output  : gross 98 BAR, execution fee 0 BAR, owner net 98 BAR
//     indexes : 7 global, 7 owner entries
//     escrow  : 6700 FOO, 0 BAR
//     pending : 0 FOO / 0 BAR execution fees
//
// [SCENARIO] 2. A caller outside the mapped role cannot execute
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [SCENARIO] 3. Halt blocks the mapped single-hop executor
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-027]"
// [SCENARIO] 4. Zero and over-remaining input are rejected
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-014]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-014]"
// [SCENARIO] 5. Expired orders cannot be executed
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-012]"
// [SCENARIO] 6. Route must match the order and stay single-hop
// [EXPECT] reverted with "[GNOSWAP-ROUTER-014]"
// [EXPECT] reverted with "[GNOSWAP-ROUTER-004]"
// [SCENARIO] done
