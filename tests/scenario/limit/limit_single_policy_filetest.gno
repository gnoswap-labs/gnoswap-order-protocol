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
	limitSinglePolicyFeeTier     uint32 = 500
	limitSinglePolicyMaxApprove  int64  = 9223372036854775806
	limitSinglePolicyOrderInput  int64  = 1000
	limitSinglePolicyOrderOutput int64  = 900
	limitSinglePolicyFillInput   int64  = 100
	limitSinglePolicyRoute              = "gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500"
	limitSinglePolicyWrongRoute         = "gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500"
	limitSinglePolicyMultiRoute         = "gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:500*POOL*gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500"
)

var (
	limitSinglePolicyAdminAddr         = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	limitSinglePolicyOwnerAddr         = testutils.TestAddress("ls-policy-owner")
	limitSinglePolicyDefaultKeeper     = testutils.TestAddress("ls-policy-default")
	limitSinglePolicyBackupKeeper      = testutils.TestAddress("ls-policy-backup")
	limitSinglePolicyAdminRealm        = testing.NewUserRealm(limitSinglePolicyAdminAddr)
	limitSinglePolicyOwnerRealm        = testing.NewUserRealm(limitSinglePolicyOwnerAddr)
	limitSinglePolicyDefaultRealm      = testing.NewUserRealm(limitSinglePolicyDefaultKeeper)
	limitSinglePolicyBackupRealm       = testing.NewUserRealm(limitSinglePolicyBackupKeeper)
	limitSinglePolicyFooPath           = "gno.land/r/onbloc/foo.FOO"
	limitSinglePolicyBarPath           = "gno.land/r/onbloc/bar.BAR"
	limitSinglePolicyDefaultOrderID    uint64
	limitSinglePolicyBackupOrderID     uint64
	limitSinglePolicyRegularOrderID    uint64
	limitSinglePolicyUnauthorizedID    uint64
	limitSinglePolicyGuardOrderID      uint64
	limitSinglePolicyExpiredOrderID    uint64
	limitSinglePolicyMultiRouteOrderID uint64
)

func main(cur realm) {
	setupLimitSinglePolicy(cur)
	exerciseDefaultAndRemappedRoles(cur)
	rejectUnauthorizedSingleExecution(cur)
	rejectHaltedSingleExecution(cur)
	rejectInvalidSingleAmounts(cur)
	rejectExpiredSingleExecution(cur)
	rejectMismatchedSingleRoute(cur)
	println("[SCENARIO] done")
}

func setupLimitSinglePolicy(cur realm) {
	testing.SetRealm(limitSinglePolicyAdminRealm)
	h.CreatePool(0, cur, limitSinglePolicyFeeTier)
	h.Fund(0, cur, limitSinglePolicyFooPath, limitSinglePolicyOwnerAddr, 5000000000)
	h.Fund(0, cur, limitSinglePolicyBarPath, limitSinglePolicyOwnerAddr, 5000000000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, limitSinglePolicyDefaultKeeper)
	lo.SetExecutionFeeRate(cross(cur), 0)
	router.SetSwapFee(cross(cur), 0)

	testing.SetRealm(limitSinglePolicyOwnerRealm)
	h.Mint(0, cur, limitSinglePolicyFeeTier, "10000000")
	foo.Approve(cross(cur), lo.Address(), limitSinglePolicyMaxApprove)
	bar.Approve(cross(cur), lo.Address(), limitSinglePolicyMaxApprove)

	limitSinglePolicyDefaultOrderID = createLimitSinglePolicyOrder(cur, time.Now().Unix()+3600)
	limitSinglePolicyBackupOrderID = createLimitSinglePolicyOrder(cur, time.Now().Unix()+3600)
	limitSinglePolicyRegularOrderID = createLimitSinglePolicyOrder(cur, time.Now().Unix()+3600)
	limitSinglePolicyUnauthorizedID = createLimitSinglePolicyOrder(cur, time.Now().Unix()+3600)
	limitSinglePolicyGuardOrderID = createLimitSinglePolicyOrder(cur, time.Now().Unix()+3600)
	limitSinglePolicyMultiRouteOrderID = createLimitSinglePolicyOrder(cur, time.Now().Unix()+3600)
	limitSinglePolicyExpiredOrderID = createLimitSinglePolicyOrder(cur, time.Now().Unix()+600)
}

func createLimitSinglePolicyOrder(cur realm, expiresAt int64) uint64 {
	return lo.CreateOrder(
		cross(cur), limitSinglePolicyFooPath, limitSinglePolicyBarPath,
		limitSinglePolicyOrderInput, limitSinglePolicyOrderOutput, 0, expiresAt,
	)
}

func exerciseDefaultAndRemappedRoles(cur realm) {
	println("[SCENARIO] Default Limit keeper executes single-hop; remapping is independent of ExecuteOrder")

	testing.SetRealm(limitSinglePolicyDefaultRealm)

	ownerBarBefore := bar.BalanceOf(limitSinglePolicyOwnerAddr)
	actualInput, routerOutput := lo.ExecuteOrderSingle(
		cross(cur), limitSinglePolicyDefaultOrderID, limitSinglePolicyFillInput, limitSinglePolicyRoute, "0",
	)
	h.Eq(limitSinglePolicyFillInput, actualInput)
	h.Ok(routerOutput > 0, "default Limit keeper must receive a successful single-hop fill")
	h.Eq(ownerBarBefore+routerOutput, bar.BalanceOf(limitSinglePolicyOwnerAddr))
	h.Eq(plimit.OrderStatusPartiallyFilled, lo.GetOrder(limitSinglePolicyDefaultOrderID).Status(time.Now().Unix()))

	testing.SetRealm(limitSinglePolicyAdminRealm)

	backupRole := keeper.AddRole(cross(cur), "LIMIT_BACKUP_KEEPER")
	keeper.SetTargetFunctionRole(cross(cur), keeper.LimitTarget, keeper.SelectorExecuteOrderSingle, backupRole)
	keeper.GrantRole(cross(cur), backupRole, limitSinglePolicyBackupKeeper)

	testing.SetRealm(limitSinglePolicyBackupRealm)

	backupInput, backupOutput := lo.ExecuteOrderSingle(
		cross(cur), limitSinglePolicyBackupOrderID, limitSinglePolicyFillInput, limitSinglePolicyRoute, "0",
	)
	h.Eq(limitSinglePolicyFillInput, backupInput)
	h.Ok(backupOutput > 0, "remapped single-hop role must execute the order")

	testing.SetRealm(limitSinglePolicyDefaultRealm)

	regularInput, regularOutput := lo.ExecuteOrder(
		cross(cur), limitSinglePolicyRegularOrderID, limitSinglePolicyFillInput, limitSinglePolicyRoute, "100",
	)
	h.Eq(limitSinglePolicyFillInput, regularInput)
	h.Ok(regularOutput > 0, "remapping ExecuteOrderSingle must not change ExecuteOrder authorization")
}

func rejectUnauthorizedSingleExecution(cur realm) {
	testing.SetRealm(limitSinglePolicyDefaultRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-026]", func() {
		lo.ExecuteOrderSingle(
			cross(cur), limitSinglePolicyUnauthorizedID, limitSinglePolicyFillInput, limitSinglePolicyRoute, "0",
		)
	})
}

func rejectHaltedSingleExecution(cur realm) {
	testing.SetRealm(limitSinglePolicyAdminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, true)

	testing.SetRealm(limitSinglePolicyBackupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-027]", func() {
		lo.ExecuteOrderSingle(
			cross(cur), limitSinglePolicyGuardOrderID, limitSinglePolicyFillInput, limitSinglePolicyRoute, "0",
		)
	})

	testing.SetRealm(limitSinglePolicyAdminRealm)
	halt.SetHalted(cross(cur), halt.TargetLimit, halt.OperationExecute, false)
}

func rejectInvalidSingleAmounts(cur realm) {
	testing.SetRealm(limitSinglePolicyBackupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrderSingle(
			cross(cur), limitSinglePolicyGuardOrderID, 0, limitSinglePolicyRoute, "0",
		)
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-014]", func() {
		lo.ExecuteOrderSingle(
			cross(cur), limitSinglePolicyGuardOrderID, limitSinglePolicyOrderInput+1, limitSinglePolicyRoute, "0",
		)
	})
}

func rejectExpiredSingleExecution(cur realm) {
	testing.SkipHeights(601)
	h.Eq(plimit.OrderStatusExpired, lo.GetOrder(limitSinglePolicyExpiredOrderID).Status(time.Now().Unix()))

	testing.SetRealm(limitSinglePolicyBackupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-012]", func() {
		lo.ExecuteOrderSingle(
			cross(cur), limitSinglePolicyExpiredOrderID, limitSinglePolicyFillInput, limitSinglePolicyRoute, "0",
		)
	})
}

func rejectMismatchedSingleRoute(cur realm) {
	testing.SetRealm(limitSinglePolicyBackupRealm)
	h.Aborts(0, cur, "[GNOSWAP-ROUTER-014]", func() {
		lo.ExecuteOrderSingle(
			cross(cur), limitSinglePolicyGuardOrderID, limitSinglePolicyFillInput, limitSinglePolicyWrongRoute, "0",
		)
	})
	h.Aborts(0, cur, "[GNOSWAP-ROUTER-004]", func() {
		lo.ExecuteOrderSingle(
			cross(cur), limitSinglePolicyMultiRouteOrderID, limitSinglePolicyFillInput, limitSinglePolicyMultiRoute, "0",
		)
	})
}

// Output:
// [SCENARIO] Default Limit keeper executes single-hop; remapping is independent of ExecuteOrder
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-026]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-027]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-014]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-014]"
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-012]"
// [EXPECT] reverted with "[GNOSWAP-ROUTER-014]"
// [EXPECT] reverted with "[GNOSWAP-ROUTER-004]"
// [SCENARIO] done
