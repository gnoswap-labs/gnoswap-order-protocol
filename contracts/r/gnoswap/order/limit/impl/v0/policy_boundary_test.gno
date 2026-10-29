package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

func TestLimitExactExpiryStopsFillsButAllowsRefunds(cur realm, t *testing.T) {
	unitPrepare(cur)

	config := lo.GetConfig()
	defer unitRestoreConfig(cur, config)

	lo.SetExecutionFeeRate(cross(cur), 0)
	lo.SetDustThreshold(cross(cur), 0)
	lo.SetOrderDeadlines(cross(cur), 1, 3600)

	expiresAt := time.Now().Unix() + 10
	alice := unitCreate(cur, unitAlice, 1000, 100, expiresAt)
	bob := unitCreate(cur, unitBob, 300, 100, expiresAt)

	testing.SkipHeights(1)
	uassert.Equal(t, expiresAt-5, time.Now().Unix())

	_, output := unitExecute(cur, alice, 400)
	ownerOutput := bar.BalanceOf(unitAlice)

	uassert.True(t, output >= 40)

	testing.SkipHeights(1)
	uassert.Equal(t, expiresAt, time.Now().Unix())

	before := unitReadSettlement(alice, unitAlice)
	uassert.True(t, before.order.Status(time.Now().Unix()) == plimit.OrderStatusExpired)
	testing.SetRealm(testing.NewUserRealm(unitKeeper))
	uassert.AbortsContains(t, cur, errOrderExpired, func() {
		lo.ExecuteOrder(cross(cur), alice, 600, unitRoute, "100")
	})
	unitAssertSettlementUnchanged(t, before, alice, unitAlice)

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(600), lo.CancelOrder(cross(cur), alice))
	uassert.Equal(t, before.ownerInput+600, foo.BalanceOf(unitAlice))
	uassert.Equal(t, ownerOutput, bar.BalanceOf(unitAlice))
	uassert.True(t, lo.GetOrder(alice) == nil)
	uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, alice)))

	bobBefore := foo.BalanceOf(unitBob)
	aliceBefore := foo.BalanceOf(unitAlice)
	expired, _ := lo.CleanupExpiredOrders(cross(cur), alice, 1)
	uassert.Equal(t, 1, expired)
	uassert.Equal(t, bobBefore+300, foo.BalanceOf(unitBob))
	uassert.Equal(t, aliceBefore, foo.BalanceOf(unitAlice))
	uassert.True(t, lo.GetOrder(bob) == nil)
	uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitBob, bob)))
	uassert.Equal(t, before.escrowInput-900, foo.BalanceOf(lo.Address()))
}

func TestLimitAdmissionPolicyUpdatesLeaveExistingOrdersExecutable(cur realm, t *testing.T) {
	unitPrepare(cur)

	config := lo.GetConfig()
	defer unitRestoreConfig(cur, config)

	lo.SetExecutionFeeRate(cross(cur), 0)
	lo.SetDustThreshold(cross(cur), 0)
	lo.SetMinMakingAmount(cross(cur), 100)
	lo.SetOrderDeadlines(cross(cur), 10, 1000)

	expiresAt := time.Now().Unix() + 100
	alice := unitCreate(cur, unitAlice, 1000, 100, expiresAt)
	bob := unitCreate(cur, unitBob, 1000, 100, expiresAt)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetMinMakingAmount(cross(cur), 2000)
	lo.SetOrderDeadlines(cross(cur), 200, 500)

	before := unitReadSettlement(alice, unitAlice)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.AbortsContains(t, cur, errInvalidMakingAmount, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 1000, 100, 0, time.Now().Unix()+300)
	})
	uassert.AbortsContains(t, cur, errDeadlineTooShort, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 2000, 100, 0, expiresAt)
	})
	unitAssertSettlementUnchanged(t, before, alice, unitAlice)
	uassert.Equal(t, expiresAt, lo.GetOrder(alice).ExpiresAt())
	input, output := unitExecute(cur, alice, 400)
	uassert.Equal(t, int64(400), input)
	uassert.Equal(t, before.ownerOutput+output, bar.BalanceOf(unitAlice))
	uassert.Equal(t, int64(600), lo.GetOrder(alice).RemainingInput())
	uassert.Equal(t, expiresAt, lo.GetOrder(alice).ExpiresAt())
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.Equal(t, int64(600), lo.CancelOrder(cross(cur), alice))
	uassert.Equal(t, before.ownerInput+600, foo.BalanceOf(unitAlice))
	bobBefore := foo.BalanceOf(unitBob)
	testing.SetRealm(testing.NewUserRealm(unitBob))
	uassert.Equal(t, int64(1000), lo.CancelOrder(cross(cur), bob))
	uassert.Equal(t, bobBefore+1000, foo.BalanceOf(unitBob))
	uassert.Equal(t, before.escrowInput-2000, foo.BalanceOf(lo.Address()))
	uassert.True(t, lo.GetOrder(alice) == nil && lo.GetOrder(bob) == nil)
}
