package impl

import (
	"testing"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	_ "gno.land/r/gnoswap/pool/v1"
	"gno.land/r/gnoswap/position"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/router/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	unitFooPath          = "gno.land/r/onbloc/foo.FOO"
	unitBarPath          = "gno.land/r/onbloc/bar.BAR"
	unitRoute            = unitFooPath + ":" + unitBarPath + ":500"
	unitMaxApprove int64 = 9223372036854775806
)

var (
	unitAdmin        = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	unitKeeper       = testutils.TestAddress("limit-unit-keeper")
	unitAlice        = testutils.TestAddress("limit-unit-alice")
	unitBob          = testutils.TestAddress("limit-unit-bob")
	unitLastPoolTime int64
)

// Like DCA's ensureStack, retain the real pool but advance the reset test clock
// past its last observation. Calls use the public proxy so custody matches the
// address checked by Limit's balance-delta reconciliation.
func unitPrepare(cur realm) {
	if now := time.Now().Unix(); now <= unitLastPoolTime {
		testing.SkipHeights((unitLastPoolTime-now)/5 + 1)
	}

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, unitKeeper)

	if pool.ExistsPoolPath(pool.GetPoolPath(unitBarPath, unitFooPath, 500)) {
		return
	}

	poolAddress := access.MustGetAddress(prbac.ROLE_POOL.String())
	gns.Approve(cross(cur), poolAddress, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), unitBarPath, unitFooPath, 500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Approve(cross(cur), poolAddress, unitMaxApprove)
	bar.Approve(cross(cur), poolAddress, unitMaxApprove)
	position.Mint(cross(cur), unitBarPath, unitFooPath, 500, -10000, 10000,
		"100000000", "100000000", "0", "0", time.Now().Unix()+3600, unitAdmin, "")
	unitLastPoolTime = time.Now().Unix()
}

func unitCreate(cur realm, owner address, making, taking, expiresAt int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Transfer(cross(cur), owner, making)
	testing.SetRealm(testing.NewUserRealm(owner))
	foo.Approve(cross(cur), lo.Address(), unitMaxApprove)

	return lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, making, taking, 0, expiresAt)
}

func unitExecute(cur realm, orderID uint64, amount int64) (int64, int64) {
	testing.SetRealm(testing.NewUserRealm(unitKeeper))

	actualInput, output := lo.ExecuteOrder(cross(cur), orderID, amount, unitRoute, "100")
	unitLastPoolTime = time.Now().Unix()

	return actualInput, output
}

func unitRestoreConfig(cur realm, config *plimit.Config) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), config.ExecutionFeeRate())
	lo.SetMinMakingAmount(cross(cur), config.MinMakingAmount())
	lo.SetDustThreshold(cross(cur), config.DustThreshold())
	lo.SetOrderDeadlines(cross(cur), config.MinOrderDuration(), config.MaxOrderDuration())
	lo.SetMaxCleanupBatchSize(cross(cur), config.MaxCleanupBatchSize())
}
