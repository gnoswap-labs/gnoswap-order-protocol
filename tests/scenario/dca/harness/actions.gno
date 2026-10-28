package harness

import (
	"strconv"
	"strings"
	"time"

	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/common"
	dca "gno.land/r/gnoswap/order/dca"
	pool "gno.land/r/gnoswap/pool"
	router "gno.land/r/gnoswap/router"
)

const (
	minSqrtRatioPlusOne  = "4295128740"
	maxSqrtRatioMinusOne = "1461446703485210103287273052203988822378723970341"
)

// BalanceOf returns a GRC20 balance.
func BalanceOf(token string, addr address) int64 { return common.BalanceOf(token, addr) }

// Escrow returns the DCA realm's balance of a token.
func Escrow(token string) int64 { return common.BalanceOf(token, dca.Address()) }

// Create, called as the order owner, funds the owner with exactly the
// deposit, creates the order, and checks the deposit, escrow, creation fee,
// the new order, its execution logs, and that no existing order's claimable
// output changes.
func Create(_ int, rlm realm, inputToken string, outputToken string, interval int64, slotOffset int64, ape int64, count int64) *Order {
	owner := rlm.Address()
	gid := GroupID(inputToken, outputToken, interval, slotOffset)
	input := ape * count
	cfee := ceilDiv(input*creationRate, BPS)
	deposit := input + cfee

	Fund(0, rlm, inputToken, deposit)

	g := groups[gid]
	now := time.Now().Unix()

	if g == nil {
		g = &Group{
			ID: gid, InputToken: inputToken, OutputToken: outputToken, Interval: interval, SlotOffset: slotOffset,
			accs: []*u256.Uint{u256.Zero()},
		}
		groups[gid] = g
		groupList = append(groupList, g)
	}

	before := map[uint64]int64{}

	for _, o := range orderList {
		if o.Active {
			before[o.ID] = dca.GetClaimableAmount(o.ID)
		}
	}

	ownerBalance := BalanceOf(inputToken, owner)
	escrow := Escrow(inputToken)
	pendingCF := dca.GetPendingCreationFeeAmount(inputToken)

	id := dca.CreateOrder(cross(rlm), inputToken, outputToken, interval, slotOffset, ape, count)

	Eq(ownerBalance-deposit, BalanceOf(inputToken, owner))
	Eq(escrow+deposit, Escrow(inputToken))
	Eq(pendingCF+cfee, dca.GetPendingCreationFeeAmount(inputToken))
	creationFees[inputToken] += cfee

	if g.OrderAmount() == 0 {
		g.Next = firstSlot(now, interval, slotOffset) // a new or idle group waits for its slot
	}

	o := &Order{
		ID: id, Owner: owner, GroupID: gid, Ape: ape, Start: g.Round, End: g.Round + uint64(count),
		Released: g.Round, Active: true, debt: g.Acc(),
	}
	g.Orders = append(g.Orders, o)
	orders[id] = o
	orderList = append(orderList, o)

	order := MustOrder(dca.GetOrder(id))
	Eq(owner, order.Owner())
	Eq(gid, order.GroupID())
	Eq(ape, order.AmountPerExecution())
	Eq(count, order.ExecutionCount())
	Eq(g.Round, order.StartRound())
	Eq(o.End, order.EndRound())
	Eq(int64(0), dca.GetClaimableAmount(id))

	for oid, amount := range before {
		Eq(amount, dca.GetClaimableAmount(oid))
	}

	CheckAll()

	return o
}

// RoundQuote holds the fields of GetExecutionQuote and the router fee
// computed from an independent pool dry swap.
type RoundQuote struct {
	AmountIn, ExecutionFee, SwapIn, SwapOut, RouterFee, ProtocolFee, OrderOut int64
	PoolFee                                                                   uint32
	JSON                                                                      string
}

// Quote reads GetExecutionQuote and checks it against the model and an
// independent DrySwap of the selected pool.
func Quote(groupID string) RoundQuote {
	g := ModelGroup(groupID)
	q := dca.GetExecutionQuote(groupID)
	r := RoundQuote{JSON: q}
	r.AmountIn = ParseInt(Field(q, "amountIn"))
	r.ExecutionFee = ParseInt(Field(q, "executionFeeAmount"))
	r.SwapIn = ParseInt(Field(q, "swapAmountIn"))
	r.SwapOut = ParseInt(Field(q, "expectedAmountOut"))
	r.ProtocolFee = ParseInt(Field(q, "expectedProtocolFeeAmount"))
	r.OrderOut = ParseInt(Field(q, "expectedOrderAmountOut"))

	Eq(g.OrderAmount(), r.AmountIn)
	Eq(r.AmountIn*executionRate/BPS, r.ExecutionFee)
	Eq(r.AmountIn-r.ExecutionFee, r.SwapIn)
	Eq(r.SwapOut*protocolRate/BPS, r.ProtocolFee)
	Eq(r.SwapOut-r.ProtocolFee, r.OrderOut)
	Eq(protocolRate, ParseInt(Field(q, "protocolFeeRate")))

	selected := Field(q, "selectedPool")
	if selected == "" {
		return r
	}

	r.PoolFee = uint32(ParseInt(selected[strings.LastIndex(selected, ":")+1:]))
	poolOut := DryPoolOut(g.InputToken, g.OutputToken, r.PoolFee, r.SwapIn)
	r.RouterFee = poolOut * int64(router.GetSwapFee()) / BPS
	Eq(poolOut-r.RouterFee, r.SwapOut)

	return r
}

// Execute, called as the executor, runs the group's next round with the
// quoted input and output as expectedAmountIn and amountOutMin.
func Execute(_ int, rlm realm, groupID string) (int64, int64) {
	r := Quote(groupID)
	return ExecuteWith(0, rlm, groupID, r.AmountIn, r.SwapOut)
}

// ExecuteWith, called as the executor, runs the group's next round and
// checks every transfer: the execution fee to the caller, the router and
// protocol fee to protocol_fee (pending while GnoSwap halts collection),
// the input sold, and the output credited to orders.
func ExecuteWith(_ int, rlm realm, groupID string, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	g := ModelGroup(groupID)
	r := Quote(groupID)
	now := time.Now().Unix()
	Ok(now >= g.Next, "harness: round not due")

	executor := rlm.Address()
	in, out := g.InputToken, g.OutputToken
	executorIn := BalanceOf(in, executor)
	pfOut := BalanceOf(out, ProtocolFeeAddr)
	escrowIn := Escrow(in)
	escrowOut := Escrow(out)

	executedIn, executedOut := dca.ExecuteGroup(cross(rlm), groupID, expectedAmountIn, amountOutMin)

	Eq(r.AmountIn, executedIn)
	Eq(r.SwapOut-r.ProtocolFee, executedOut)
	Eq(executorIn+r.ExecutionFee, BalanceOf(in, executor))
	Eq(escrowIn-executedIn, Escrow(in))

	if pfHalted {
		Eq(pfOut, BalanceOf(out, ProtocolFeeAddr))
		Eq(escrowOut+executedOut+r.ProtocolFee, Escrow(out))
		pendingPF[out] += r.ProtocolFee
		routerPendPF[out] += r.RouterFee
	} else {
		Eq(pfOut+r.RouterFee+routerPendPF[out]+r.ProtocolFee+pendingPF[out], BalanceOf(out, ProtocolFeeAddr))
		Eq(escrowOut+executedOut-pendingPF[out], Escrow(out))
		pendingPF[out] = 0
		routerPendPF[out] = 0
	}

	Eq(pendingPF[out], dca.GetPendingProtocolFeeAmount(out))

	scheduled := g.Next
	g.Round++
	delta := u256.MulDiv(u256.NewUint(uint64(executedOut)), q128, u256.NewUint(uint64(executedIn)))
	g.accs = append(g.accs, u256.Zero().Add(g.accs[len(g.accs)-1], delta))
	g.TotalOut += executedOut
	g.LastIn, g.LastOut = executedIn, executedOut
	g.Next = nextSlot(scheduled, now, g.Interval)

	for _, o := range g.Orders {
		if o.Active && o.Start < g.Round && g.Round <= o.End {
			o.FloorSum += executedOut * o.Ape / executedIn
			o.Rounds++
		}
	}

	CheckAll()

	return executedIn, executedOut
}

// Claim, called by anyone, claims an order; the output goes to its owner.
func Claim(_ int, rlm realm, o *Order) int64 {
	token := ModelGroup(o.GroupID).OutputToken
	ownerBalance := BalanceOf(token, o.Owner)
	escrow := Escrow(token)
	want, _ := o.pay()

	got := dca.Claim(cross(rlm), o.ID)

	Eq(want, got)
	Eq(ownerBalance+want, BalanceOf(token, o.Owner))
	Eq(escrow-want, Escrow(token))
	CheckAll()

	return got
}

// Cancel, called as the owner, cancels an order and checks the refund of
// its unexecuted rounds and the output paid.
func Cancel(_ int, rlm realm, o *Order) (int64, int64) {
	g := ModelGroup(o.GroupID)
	ownerIn := BalanceOf(g.InputToken, o.Owner)
	ownerOut := BalanceOf(g.OutputToken, o.Owner)
	escrowIn := Escrow(g.InputToken)

	wantRefund := int64(0)
	if !o.Ended() {
		wantRefund = o.Ape * int64(o.End-g.Round)
	}

	wantClaim := o.Owed()
	o.settle(wantClaim)
	o.Refunded = wantRefund
	o.finalize()

	refund, claimed := dca.CancelOrder(cross(rlm), o.ID)

	Eq(wantRefund, refund)
	Eq(wantClaim, claimed)
	Eq(ownerIn+wantRefund, BalanceOf(g.InputToken, o.Owner))
	Eq(ownerOut+wantClaim, BalanceOf(g.OutputToken, o.Owner))
	Eq(escrowIn-wantRefund, Escrow(g.InputToken))
	CheckAll()

	return refund, claimed
}

// ClaimGroup, called by anyone, runs one ClaimGroupOrders page and checks
// the examined orders, the count, the cursor, and every owner's payout.
func ClaimGroup(_ int, rlm realm, groupID string, startAfter uint64, maxCount int) (int, uint64) {
	g := ModelGroup(groupID)
	limit := int64(maxCount)

	if limit > maxClaimBatch {
		limit = maxClaimBatch
	}

	page := []*Order{}
	hasMore := false

	for _, o := range g.Orders {
		if !o.Active || o.ID <= startAfter {
			continue
		}

		if int64(len(page)) == limit {
			hasMore = true
			break
		}

		page = append(page, o)
	}

	before := map[address]int64{}
	want := map[address]int64{}

	for _, o := range page {
		before[o.Owner] = BalanceOf(g.OutputToken, o.Owner)
	}

	wantCount := 0

	for _, o := range page {
		amount, updated := o.pay()
		want[o.Owner] += amount

		if updated {
			wantCount++
		}
	}

	wantCursor := uint64(0)
	if hasMore {
		wantCursor = page[len(page)-1].ID
	}

	count, cursor := dca.ClaimGroupOrders(cross(rlm), groupID, startAfter, maxCount)

	Eq(wantCount, count)
	Eq(wantCursor, cursor)

	for owner, balance := range before {
		Eq(balance+want[owner], BalanceOf(g.OutputToken, owner))
	}

	CheckAll()

	return count, cursor
}

// ClaimGroupAll pages ClaimGroupOrders from startAfter until the cursor is
// 0 and returns the number of pages.
func ClaimGroupAll(_ int, rlm realm, groupID string, startAfter uint64, maxCount int) int {
	pages := 0
	cursor := startAfter

	for {
		_, cursor = ClaimGroup(0, rlm, groupID, cursor, maxCount)
		pages++

		if cursor == 0 {
			return pages
		}
	}
}

// WithdrawCreationFee, called as admin, withdraws a creation fee and checks
// the recipient, the pending fee, and the escrow.
func WithdrawCreationFee(_ int, rlm realm, token string, recipient address, amount int64) {
	recipientBalance := BalanceOf(token, recipient)
	escrow := Escrow(token)

	dca.WithdrawCreationFee(cross(rlm), token, recipient, amount)

	Eq(recipientBalance+amount, BalanceOf(token, recipient))
	Eq(escrow-amount, Escrow(token))
	creationFees[token] -= amount
	withdrawnFees[token] += amount
	Eq(creationFees[token], dca.GetPendingCreationFeeAmount(token))
	CheckAll()
}

// WithdrawAllCreationFees, called as admin, withdraws every pending
// creation fee to the admin.
func WithdrawAllCreationFees(_ int, rlm realm) {
	for _, token := range tokens {
		if creationFees[token] > 0 {
			WithdrawCreationFee(0, rlm, token, rlm.Address(), creationFees[token])
		}
	}
}

// DryPoolOut quotes a pool directly, as the realm's pool selection does.
func DryPoolOut(inputToken string, outputToken string, fee uint32, amountIn int64) int64 {
	zeroForOne := inputToken < outputToken
	token0, token1 := inputToken, outputToken
	limit := minSqrtRatioPlusOne

	if !zeroForOne {
		token0, token1 = outputToken, inputToken
		limit = maxSqrtRatioMinusOne
	}

	amount0, amount1, err := pool.DrySwap(token0, token1, fee, zeroForOne, strconv.FormatInt(amountIn, 10), limit)
	if err != nil {
		panic(err.Error())
	}

	consumed, output := amount0, amount1
	if !zeroForOne {
		consumed, output = amount1, amount0
	}

	Eq(amountIn, ParseInt(consumed))

	return -ParseInt(output)
}
