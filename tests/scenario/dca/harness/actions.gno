package harness

import (
	"strconv"
	"strings"
	"time"

	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/common"
	dca "gno.land/r/gnoswap/order/dca"
	pool "gno.land/r/gnoswap/pool"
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
// order input, creates the order, and checks that exactly the input is
// escrowed, the new order, its execution logs, and that no existing order's
// claimable output changes.
func Create(_ int, rlm realm, inputToken string, outputToken string, interval int64, slotOffset int64, ape int64, count int64) *Order {
	owner := rlm.Address()
	gid := GroupID(inputToken, outputToken, interval, slotOffset)
	deposit := ape * count // no creation fee: the deposit is the input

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

	id := dca.CreateOrder(cross(rlm), inputToken, outputToken, interval, slotOffset, ape, count)

	Eq(ownerBalance-deposit, BalanceOf(inputToken, owner))
	Eq(escrow+deposit, Escrow(inputToken))

	if g.OrderAmount() == 0 {
		g.Next = firstSlot(now, interval, slotOffset) // a new or idle group waits for its slot
	}

	// With no order selling, the joining order's rate restarts the bound.
	if g.OrderAmount() == 0 || executionRate > g.MaxRate {
		g.MaxRate = executionRate
	}

	o := &Order{
		ID: id, Owner: owner, GroupID: gid, Ape: ape, Start: g.Round, End: g.Round + uint64(count),
		Released: g.Round, Rate: executionRate, Active: true, debt: g.Acc(),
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
	Eq(executionRate, order.ExecutionFeeRate())
	Eq(int64(0), dca.GetClaimableAmount(id))

	for oid, amount := range before {
		Eq(amount, dca.GetClaimableAmount(oid))
	}

	CheckAll()
	Info("CreateOrder by " + Name(owner))
	Detail("input", symbol(inputToken)+" -> "+symbol(outputToken)+", interval "+itoa(interval)+"s, slot offset "+itoa(slotOffset)+
		", "+Amount(ape, inputToken)+" per round, "+itoa(count)+" rounds, execution fee "+itoa(executionRate)+" bps")
	Detail("order", "#"+utoa(id)+" in "+Label(gid)+", rounds "+roundRange(o.Start+1, o.End)+
		", deposit "+Amount(deposit, inputToken)+", next round at "+itoa(g.Next))
	PrintLogs(id)
	PrintEscrow()

	return o
}

// RoundQuote holds the fields of GetExecutionQuote, checked against an
// independent pool dry swap.
type RoundQuote struct {
	AmountIn     int64 // the whole round input, all of it swapped
	SwapOut      int64 // pool output of the round, all of it credited to the orders
	MaxFeeRate   int64 // the group's maximum order execution fee rate
	ExecutionFee int64 // the most the orders' execution fees take: SwapOut - OrderOut
	OrderOut     int64 // floor(SwapOut * (10000 - MaxFeeRate) / 10000), the least left to the orders
	PoolFee      uint32
	JSON         string
}

// Quote reads GetExecutionQuote and checks it against the model and an
// independent DrySwap of the selected pool. The round swaps on the pool
// directly, so no router fee is taken from the swap output.
func Quote(groupID string) RoundQuote {
	g := ModelGroup(groupID)
	q := dca.GetExecutionQuote(groupID)
	r := RoundQuote{JSON: q}
	r.AmountIn = ParseInt(Field(q, "amountIn"))
	r.SwapOut = ParseInt(Field(q, "expectedAmountOut"))
	r.MaxFeeRate = ParseInt(Field(q, "maxExecutionFeeRate"))
	r.ExecutionFee = ParseInt(Field(q, "expectedExecutionFeeAmount"))
	r.OrderOut = ParseInt(Field(q, "expectedOrderAmountOut"))

	Eq(g.OrderAmount(), r.AmountIn)
	Eq(g.MaxRate, r.MaxFeeRate)
	Eq(r.MaxFeeRate, ParseInt(Field(q, "executionFeeRate")))
	Eq(r.SwapOut*(BPS-r.MaxFeeRate)/BPS, r.OrderOut)
	Eq(r.SwapOut-r.OrderOut, r.ExecutionFee)
	Ok(!strings.Contains(q, "protocolFee"), "the quote has no separate protocol fee")

	selected := Field(q, "selectedPool")
	if selected == "" {
		return r
	}

	r.PoolFee = uint32(ParseInt(selected[strings.LastIndex(selected, ":")+1:]))
	poolOut := DryPoolOut(g.InputToken, g.OutputToken, r.PoolFee, r.AmountIn)
	Eq(poolOut, r.SwapOut)

	return r
}

// Execute, called as the executor, runs the group's next round with the
// quoted input and output as expectedAmountIn and amountOutMin.
func Execute(_ int, rlm realm, groupID string) (int64, int64) {
	r := Quote(groupID)
	return ExecuteWith(0, rlm, groupID, r.AmountIn, r.SwapOut)
}

// ExecuteWith, called as the executor, runs the group's next round and
// checks every transfer: the whole input sold, the whole output credited
// to the orders, and the execution fee earlier payouts left pending to
// protocol_fee (still pending while GnoSwap halts protocol fee
// collection). The round charges no fee. The executor earns no tokens:
// its balances of both tokens must not move.
func ExecuteWith(_ int, rlm realm, groupID string, expectedAmountIn int64, amountOutMin int64) (int64, int64) {
	g := ModelGroup(groupID)
	r := Quote(groupID)
	now := time.Now().Unix()
	Ok(now >= g.Next, "harness: round not due")

	executor := rlm.Address()
	in, out := g.InputToken, g.OutputToken
	executorIn := BalanceOf(in, executor)
	executorOut := BalanceOf(out, executor)
	pfOut := BalanceOf(out, ProtocolFeeAddr)
	escrowIn := Escrow(in)
	escrowOut := Escrow(out)

	executedIn, executedOut := dca.ExecuteGroup(cross(rlm), groupID, expectedAmountIn, amountOutMin, 0)

	Eq(r.AmountIn, executedIn)
	Eq(r.SwapOut, executedOut)
	Eq(executorIn, BalanceOf(in, executor))
	Eq(executorOut, BalanceOf(out, executor))
	Eq(escrowIn-executedIn, Escrow(in))

	forwardedFee := int64(0)

	if pfHalted {
		Eq(pfOut, BalanceOf(out, ProtocolFeeAddr))
		Eq(escrowOut+executedOut, Escrow(out))
	} else {
		forwardedFee = pendingPF[out]
		Eq(pfOut+forwardedFee, BalanceOf(out, ProtocolFeeAddr))
		Eq(escrowOut+executedOut-forwardedFee, Escrow(out))
		forwarded[out] += forwardedFee
		pendingPF[out] = 0
	}

	Eq(pendingPF[out], dca.GetPendingExecutionFeeAmount(out))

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
	Info("ExecuteGroup " + Label(groupID) + " by " + Name(executor))
	Detail("input", "expectedAmountIn "+itoa(expectedAmountIn)+", amountOutMin "+itoa(amountOutMin))
	Detail("round", utoa(g.Round)+", sold "+Amount(executedIn, in)+", swap out "+Amount(r.SwapOut, out)+
		", max order fee rate "+itoa(r.MaxFeeRate)+" bps, pending execution fee forwarded "+Amount(forwardedFee, out))
	Detail("orders", "receive "+Amount(executedOut, out)+" before their execution fees, next round at "+itoa(g.Next))
	PrintEscrow()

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
	Info("Claim order #" + utoa(o.ID) + " by " + Name(rlm.Address()))
	Detail("paid", payout(o, got))

	if o.Active {
		PrintLogs(o.ID)
	}

	PrintEscrow()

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

	wantClaim := o.settle()
	o.Refunded = wantRefund
	o.finalize()

	refund, claimed := dca.CancelOrder(cross(rlm), o.ID)

	Eq(wantRefund, refund)
	Eq(wantClaim, claimed)
	Eq(ownerIn+wantRefund, BalanceOf(g.InputToken, o.Owner))
	Eq(ownerOut+wantClaim, BalanceOf(g.OutputToken, o.Owner))
	Eq(escrowIn-wantRefund, Escrow(g.InputToken))
	CheckAll()
	Info("CancelOrder order #" + utoa(o.ID) + " by " + Name(rlm.Address()))
	Detail("refund", Amount(refund, g.InputToken))
	Detail("paid", payout(o, claimed))
	PrintEscrow()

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
	amounts := []int64{}

	for _, o := range page {
		amount, updated := o.pay()
		want[o.Owner] += amount
		amounts = append(amounts, amount)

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
	Info("ClaimGroupOrders " + Label(groupID) + " by " + Name(rlm.Address()))
	Detail("input", "startAfterID "+utoa(startAfter)+", maxCount "+itoa(int64(maxCount)))
	Detail("result", "examined "+itoa(int64(len(page)))+", claimed "+itoa(int64(count))+", next cursor "+utoa(cursor))

	for i, o := range page {
		if amounts[i] > 0 || !o.Active {
			detail := payout(o, amounts[i])
			if o.Active && o.LogCount() > 0 {
				detail += ", logs " + logRanges(o.ID)
			}

			Detail("order #"+utoa(o.ID), detail)
		}
	}

	PrintEscrow()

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

// CollectPending, called by anyone, runs CollectPendingExecutionFee for a
// token and checks that the whole pending execution fee moves to
// protocol_fee, or stays pending while GnoSwap halts protocol fee
// collection. The caller earns nothing.
func CollectPending(_ int, rlm realm, token string) (int64, int64) {
	caller := rlm.Address()
	callerBalance := BalanceOf(token, caller)
	pfBalance := BalanceOf(token, ProtocolFeeAddr)
	escrow := Escrow(token)

	wantForwarded, wantPending := pendingPF[token], int64(0)
	if pfHalted {
		wantForwarded, wantPending = 0, pendingPF[token]
	}

	forwardedFee, pendingFee := dca.CollectPendingExecutionFee(cross(rlm), token)

	Eq(wantForwarded, forwardedFee)
	Eq(wantPending, pendingFee)
	Eq(pfBalance+wantForwarded, BalanceOf(token, ProtocolFeeAddr))
	Eq(escrow-wantForwarded, Escrow(token))
	Eq(callerBalance, BalanceOf(token, caller))

	forwarded[token] += wantForwarded
	pendingPF[token] = wantPending

	CheckAll()
	Info("CollectPendingExecutionFee " + symbol(token) + " by " + Name(caller))
	Detail("fee", "forwarded "+Amount(forwardedFee, token)+", pending "+Amount(pendingFee, token))
	PrintEscrow()

	return forwardedFee, pendingFee
}
