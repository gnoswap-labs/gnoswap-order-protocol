package impl

import (
	"math"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"

	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

type unitAdmissionBalances struct {
	ownerInput  int64
	ownerOutput int64
	proxyInput  int64
	proxyOutput int64
	allowance   int64
}

func unitReadAdmissionBalances(owner address) unitAdmissionBalances {
	return unitAdmissionBalances{
		ownerInput:  foo.BalanceOf(owner),
		ownerOutput: bar.BalanceOf(owner),
		proxyInput:  foo.BalanceOf(lo.Address()),
		proxyOutput: bar.BalanceOf(lo.Address()),
		allowance:   foo.Allowance(owner, lo.Address()),
	}
}

func unitAssertAdmissionBalancesUnchanged(t *testing.T, before unitAdmissionBalances, owner address) {
	after := unitReadAdmissionBalances(owner)
	uassert.Equal(t, before.ownerInput, after.ownerInput)
	uassert.Equal(t, before.ownerOutput, after.ownerOutput)
	uassert.Equal(t, before.proxyInput, after.proxyInput)
	uassert.Equal(t, before.proxyOutput, after.proxyOutput)
	uassert.Equal(t, before.allowance, after.allowance)
}

func unitFundAndApproveAdmission(cur realm, owner address) {
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Transfer(cross(cur), owner, 1_000)
	testing.SetRealm(testing.NewUserRealm(owner))
	foo.Approve(cross(cur), lo.Address(), unitMaxApprove)
}

func TestLimitAdmissionDurationBoundaries(cur realm, t *testing.T) {
	unitPrepare(cur)

	config := lo.GetConfig()
	defer unitRestoreConfig(cur, config)

	lo.SetMinMakingAmount(cross(cur), 1)
	lo.SetOrderDeadlines(cross(cur), 10, 20)

	minID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+10)
	minOrder := lo.GetOrder(minID)
	urequire.NotNil(t, minOrder)
	uassert.Equal(t, int64(10), minOrder.ExpiresAt()-minOrder.CreatedAt())

	maxID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+20)
	maxOrder := lo.GetOrder(maxID)
	urequire.NotNil(t, maxOrder)
	uassert.Equal(t, int64(20), maxOrder.ExpiresAt()-maxOrder.CreatedAt())
	uassert.Equal(t, minID+1, maxID)

	beforeBalances := unitReadAdmissionBalances(unitAlice)
	beforeOrders := lo.GetOrders().Size()
	beforeOwners := lo.GetOrdersByOwner().Size()

	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.AbortsContains(t, cur, errDeadlineTooLong, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 100, 50, 0, time.Now().Unix()+21)
	})
	unitAssertAdmissionBalancesUnchanged(t, beforeBalances, unitAlice)
	uassert.Equal(t, beforeOrders, lo.GetOrders().Size())
	uassert.Equal(t, beforeOwners, lo.GetOrdersByOwner().Size())

	nextID := maxID + 1
	uassert.True(t, lo.GetOrder(nextID) == nil)
	uassert.True(t, !lo.GetOrders().Has(plimit.OrderKey(nextID)))
	uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, nextID)))

	thirdID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+10)
	uassert.Equal(t, nextID, thirdID)
	uassert.True(t, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, thirdID)))
	testing.SetRealm(testing.NewUserRealm(unitAlice))

	for _, id := range []uint64{minID, maxID, thirdID} {
		uassert.Equal(t, int64(100), lo.CancelOrder(cross(cur), id))
	}
}

func TestLimitAdmissionRejectsInvalidOutputAndDomainTermsWithoutSideEffects(cur realm, t *testing.T) {
	unitPrepare(cur)

	tests := []struct {
		name          string
		tokenOut      string
		making        int64
		taking        int64
		slippage      int64
		expectedError string
	}{
		{
			name:          "unregistered output token",
			tokenOut:      "gno.land/r/gnoswap/order/limit/testing/missing_output.LIMITTEST",
			making:        100,
			taking:        50,
			expectedError: errInvalidTokenOut,
		},
		{
			name:          "negative making amount",
			tokenOut:      unitBarPath,
			making:        -1,
			taking:        50,
			expectedError: errInvalidMakingAmount,
		},
		{
			name:          "negative taking amount",
			tokenOut:      unitBarPath,
			making:        100,
			taking:        -1,
			expectedError: errInvalidTakingAmount,
		},
		{
			name:          "negative slippage",
			tokenOut:      unitBarPath,
			making:        100,
			taking:        50,
			slippage:      -1,
			expectedError: errInvalidSlippage,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			config := lo.GetConfig()
			defer unitRestoreConfig(cur, config)

			testing.SetRealm(testing.NewUserRealm(unitAdmin))

			lo.SetMinMakingAmount(cross(cur), 1)
			lo.SetOrderDeadlines(cross(cur), 1, 3_600)
			baselineID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+60)
			unitFundAndApproveAdmission(cur, unitAlice)

			beforeBalances := unitReadAdmissionBalances(unitAlice)
			beforeOrders := lo.GetOrders().Size()
			beforeOwners := lo.GetOrdersByOwner().Size()

			testing.SetRealm(testing.NewUserRealm(unitAlice))
			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				lo.CreateOrder(cross(cur), unitFooPath, tt.tokenOut, tt.making, tt.taking, tt.slippage, time.Now().Unix()+60)
			})

			unitAssertAdmissionBalancesUnchanged(t, beforeBalances, unitAlice)
			uassert.Equal(t, beforeOrders, lo.GetOrders().Size())
			uassert.Equal(t, beforeOwners, lo.GetOrdersByOwner().Size())

			nextID := baselineID + 1
			uassert.True(t, lo.GetOrder(nextID) == nil)
			uassert.True(t, !lo.GetOrders().Has(plimit.OrderKey(nextID)))
			uassert.True(t, !lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, nextID)))

			validID := unitCreate(cur, unitAlice, 100, 50, time.Now().Unix()+60)
			uassert.Equal(t, nextID, validID)
			uassert.True(t, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, validID)))
			testing.SetRealm(testing.NewUserRealm(unitAlice))
			uassert.Equal(t, int64(100), lo.CancelOrder(cross(cur), baselineID))
			uassert.Equal(t, int64(100), lo.CancelOrder(cross(cur), validID))
		})
	}
}

func TestLimitAdmissionRejectsExhaustedOrderIDBeforePull(cur realm, t *testing.T) {
	unitPrepare(cur)
	orderStore := newInitializedLimitOrderStore(cur)
	urequire.NoError(t, orderStore.SetNextOrderID(0, cur, math.MaxUint64))
	implementation := NewLimitOrderImpl(orderStore)

	unitFundAndApproveAdmission(cur, unitAlice)

	beforeBalances := unitReadAdmissionBalances(unitAlice)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	uassert.AbortsContains(t, cur, errAmountOverflow, func() {
		createTestOrder(cross(cur), implementation, unitFooPath, unitBarPath, 100, 50, 0, time.Now().Unix()+3600)
	})
	unitAssertAdmissionBalancesUnchanged(t, beforeBalances, unitAlice)
	uassert.Equal(t, uint64(math.MaxUint64), orderStore.GetNextOrderID())
	uassert.Equal(t, 0, orderStore.GetOrders().Size())
	uassert.Equal(t, 0, orderStore.GetOrdersByOwner().Size())
	uassert.True(t, !orderStore.GetOrders().Has(plimit.OrderKey(math.MaxUint64)))
	uassert.True(t, !orderStore.GetOrders().Has(plimit.OrderKey(0)))
	uassert.True(t, !orderStore.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, 0)))
	uassert.True(t, !orderStore.GetOrdersByOwner().Has(plimit.OwnerOrderKey(unitAlice, math.MaxUint64)))
}

func TestLimitMinMakingThresholdBoundariesAndAtomicRejection(cur realm, t *testing.T) {
	unitPrepare(cur)

	config := lo.GetConfig()
	defer unitRestoreConfig(cur, config)

	initial := config.MinMakingAmount()

	for _, invalid := range []int64{0, -1} {
		testing.SetRealm(testing.NewUserRealm(unitAdmin))
		uassert.AbortsContains(t, cur, errInvalidConfig, func() {
			lo.SetMinMakingAmount(cross(cur), invalid)
		})
		uassert.Equal(t, initial, lo.GetConfig().MinMakingAmount())
	}

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetMinMakingAmount(cross(cur), initial+1)
	uassert.Equal(t, initial+1, lo.GetConfig().MinMakingAmount())
}
