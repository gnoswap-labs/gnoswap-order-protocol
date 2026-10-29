package impl

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	uassert "gno.land/p/nt/uassert/v0"

	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"
)

func TestCreateOrderEscrowsAndSnapshotsFeeRate(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 37)

	makingAmount := int64(2_000)
	ownerBefore := foo.BalanceOf(unitAlice)
	escrowBefore := foo.BalanceOf(lo.Address())
	orderID := unitCreate(cur, unitAlice, makingAmount, 500, time.Now().Unix()+3600)

	order := lo.GetOrder(orderID)
	if order == nil {
		t.Fatalf("created order %d is missing", orderID)
	}

	if order.ID() != orderID || order.Owner() != unitAlice || order.TokenIn() != unitFooPath || order.TokenOut() != unitBarPath {
		t.Fatalf("created order identity/terms = (%d, %v, %s, %s), want (%d, %v, %s, %s)", order.ID(), order.Owner(), order.TokenIn(), order.TokenOut(), orderID, unitAlice, unitFooPath, unitBarPath)
	}

	if order.MakingAmount() != makingAmount || order.TakingAmount() != 500 || order.ExecutionFeeRate() != 37 {
		t.Fatalf("created order terms = (%d, %d, %d), want (%d, 500, 37)", order.MakingAmount(), order.TakingAmount(), order.ExecutionFeeRate(), makingAmount)
	}

	if got := foo.BalanceOf(unitAlice); got != ownerBefore {
		t.Fatalf("owner FOO balance after escrow = %d, want unchanged %d", got, ownerBefore)
	}

	if got := foo.BalanceOf(lo.Address()) - escrowBefore; got != makingAmount {
		t.Fatalf("proxy escrow increase = %d, want %d", got, makingAmount)
	}

	ownerIndexValue := lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID))

	indexedID, ok := ownerIndexValue.(uint64)
	if !ok || indexedID != orderID {
		t.Fatalf("owner index value = %v, want order ID %d", ownerIndexValue, orderID)
	}

	if value := lo.GetOrders().Get(plimit.OrderKey(orderID)); value == nil {
		t.Fatalf("public order index omitted order %d", orderID)
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	if refunded := lo.CancelOrder(cross(cur), orderID); refunded != makingAmount {
		t.Fatalf("cleanup cancellation refund = %d, want %d", refunded, makingAmount)
	}
}

func TestCreateOrderRejectedBoundariesPreservePublicState(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetMinMakingAmount(cross(cur), 200)

	baselineID := unitCreate(cur, unitAlice, 200, 100, time.Now().Unix()+3600)
	nextExpectedID := baselineID + 1

	// Ensure a wrongly reordered validation could transfer from a funded owner;
	// compare live balances and allowance after each caught abort rather than
	// relying on filetest panic recovery to roll state back.
	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	foo.Transfer(cross(cur), unitAlice, 400)
	testing.SetRealm(testing.NewUserRealm(unitAlice))
	foo.Approve(cross(cur), lo.Address(), unitMaxApprove)

	ownerBefore := foo.BalanceOf(unitAlice)
	escrowBefore := foo.BalanceOf(lo.Address())
	allowanceBefore := foo.Allowance(unitAlice, lo.Address())
	validExpiry := time.Now().Unix() + 3600

	uassert.AbortsContains(t, cur, errInvalidMakingAmount, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 199, 100, 0, validExpiry)
	})

	if got := foo.BalanceOf(unitAlice); got != ownerBefore {
		t.Fatalf("owner FOO balance after below-minimum abort = %d, want %d", got, ownerBefore)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after below-minimum abort = %d, want %d", got, escrowBefore)
	}

	if got := foo.Allowance(unitAlice, lo.Address()); got != allowanceBefore {
		t.Fatalf("proxy allowance after below-minimum abort = %d, want %d", got, allowanceBefore)
	}

	if lo.GetOrder(nextExpectedID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, nextExpectedID)) != nil {
		t.Fatalf("below-minimum abort left order/index at candidate ID %d", nextExpectedID)
	}

	tooSoonExpiry := time.Now().Unix() + originalConfig.MinOrderDuration() - 1

	uassert.AbortsContains(t, cur, errDeadlineTooShort, func() {
		lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 200, 100, 0, tooSoonExpiry)
	})

	if got := foo.BalanceOf(unitAlice); got != ownerBefore {
		t.Fatalf("owner FOO balance after short-deadline abort = %d, want %d", got, ownerBefore)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after short-deadline abort = %d, want %d", got, escrowBefore)
	}

	if got := foo.Allowance(unitAlice, lo.Address()); got != allowanceBefore {
		t.Fatalf("proxy allowance after short-deadline abort = %d, want %d", got, allowanceBefore)
	}

	if lo.GetOrder(nextExpectedID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, nextExpectedID)) != nil {
		t.Fatalf("short-deadline abort left order/index at candidate ID %d", nextExpectedID)
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	createdAfterRejects := lo.CreateOrder(cross(cur), unitFooPath, unitBarPath, 200, 100, 0, time.Now().Unix()+3600)
	if createdAfterRejects != nextExpectedID {
		t.Fatalf("next ID after rejected creations = %d, want %d", createdAfterRejects, nextExpectedID)
	}

	if refunded := lo.CancelOrder(cross(cur), baselineID); refunded != 200 {
		t.Fatalf("baseline order refund = %d, want 200", refunded)
	}

	if refunded := lo.CancelOrder(cross(cur), createdAfterRejects); refunded != 200 {
		t.Fatalf("post-rejection order refund = %d, want 200", refunded)
	}
}

func TestCancelOrderRefundsOnlyUnsoldInputAndIsolatesOwners(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetExecutionFeeRate(cross(cur), 0)

	aliceBefore := foo.BalanceOf(unitAlice)
	bobBefore := foo.BalanceOf(unitBob)
	escrowBefore := foo.BalanceOf(lo.Address())
	aliceOrderID := unitCreate(cur, unitAlice, 1_000, 100, time.Now().Unix()+3600)
	bobOrderID := unitCreate(cur, unitBob, 500, 50, time.Now().Unix()+3600)

	actualInput, output := unitExecute(cur, aliceOrderID, 400)
	if actualInput != 400 || output <= 0 {
		t.Fatalf("partial fill = (%d, %d), want input 400 and positive output", actualInput, output)
	}

	if order := lo.GetOrder(aliceOrderID); order == nil || order.RemainingInput() != 600 {
		t.Fatalf("partially filled Alice order remaining input = %v, want 600", order)
	}

	aliceBeforeRejectedCalls := foo.BalanceOf(unitAlice)
	bobBeforeRejectedCalls := foo.BalanceOf(unitBob)
	escrowBeforeRejectedCalls := foo.BalanceOf(lo.Address())

	uassert.AbortsContains(t, cur, errNotOrderOwner, func() {
		testing.SetRealm(testing.NewUserRealm(unitBob))
		lo.CancelOrder(cross(cur), aliceOrderID)
	})
	uassert.AbortsContains(t, cur, errOrderNotFound, func() {
		testing.SetRealm(testing.NewUserRealm(unitAlice))
		lo.CancelOrder(cross(cur), bobOrderID+1)
	})

	if foo.BalanceOf(unitAlice) != aliceBeforeRejectedCalls || foo.BalanceOf(unitBob) != bobBeforeRejectedCalls || foo.BalanceOf(lo.Address()) != escrowBeforeRejectedCalls {
		t.Fatalf("rejected cancellation changed owner or proxy token balances")
	}

	if lo.GetOrder(aliceOrderID) == nil || lo.GetOrder(bobOrderID) == nil {
		t.Fatalf("rejected cancellation removed an existing order")
	}

	if lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, aliceOrderID)) == nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, bobOrderID)) == nil {
		t.Fatalf("rejected cancellation removed an existing owner index")
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	if refunded := lo.CancelOrder(cross(cur), aliceOrderID); refunded != 600 {
		t.Fatalf("Alice cancellation refund = %d, want unsold input 600", refunded)
	}

	if got := foo.BalanceOf(unitAlice) - aliceBefore; got != 600 {
		t.Fatalf("Alice FOO refund = %d, want 600", got)
	}

	if lo.GetOrder(aliceOrderID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, aliceOrderID)) != nil {
		t.Fatalf("Alice cancellation left her order or owner index")
	}

	if order := lo.GetOrder(bobOrderID); order == nil || order.RemainingInput() != 500 {
		t.Fatalf("Bob order after Alice cancellation = %v, want unchanged 500 input", order)
	}

	if got := lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitBob, bobOrderID)); got != bobOrderID {
		t.Fatalf("Bob owner index value after Alice cancellation = %v, want %d", got, bobOrderID)
	}

	if got := foo.BalanceOf(lo.Address()) - escrowBefore; got != 500 {
		t.Fatalf("proxy escrow after Alice cancellation = %d, want Bob's 500", got)
	}

	testing.SetRealm(testing.NewUserRealm(unitBob))

	if refunded := lo.CancelOrder(cross(cur), bobOrderID); refunded != 500 {
		t.Fatalf("Bob cancellation refund = %d, want 500", refunded)
	}

	if got := foo.BalanceOf(unitBob) - bobBefore; got != 500 {
		t.Fatalf("Bob FOO refund = %d, want 500", got)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after both cancellations = %d, want %d", got, escrowBefore)
	}
}

func TestCancelExpiredOrderStillRefundsOwner(cur realm, t *testing.T) {
	unitPrepare(cur)

	originalConfig := lo.GetConfig()
	defer unitRestoreConfig(cur, originalConfig)

	testing.SetRealm(testing.NewUserRealm(unitAdmin))
	lo.SetOrderDeadlines(cross(cur), 1, originalConfig.MaxOrderDuration())

	makingAmount := int64(600)
	ownerBefore := foo.BalanceOf(unitAlice)
	escrowBefore := foo.BalanceOf(lo.Address())
	expiresAt := time.Now().Unix() + 10
	orderID := unitCreate(cur, unitAlice, makingAmount, 100, expiresAt)

	testing.SkipHeights(3)

	if now := time.Now().Unix(); now < expiresAt {
		testing.SkipHeights((expiresAt-now)/5 + 1)
	}

	order := lo.GetOrder(orderID)
	if order == nil || order.Status(time.Now().Unix()) != plimit.OrderStatusExpired {
		t.Fatalf("order %d did not remain pending in expired state before cancellation", orderID)
	}

	testing.SetRealm(testing.NewUserRealm(unitAlice))

	if refunded := lo.CancelOrder(cross(cur), orderID); refunded != makingAmount {
		t.Fatalf("expired order refund = %d, want %d", refunded, makingAmount)
	}

	if got := foo.BalanceOf(unitAlice) - ownerBefore; got != makingAmount {
		t.Fatalf("owner FOO refund after expiry = %d, want %d", got, makingAmount)
	}

	if got := foo.BalanceOf(lo.Address()); got != escrowBefore {
		t.Fatalf("proxy escrow after expired cancellation = %d, want %d", got, escrowBefore)
	}

	if lo.GetOrder(orderID) != nil || lo.GetOrdersByOwner().Get(plimit.OwnerOrderKey(unitAlice, orderID)) != nil {
		t.Fatalf("expired cancellation left order %d or its owner index", orderID)
	}
}
