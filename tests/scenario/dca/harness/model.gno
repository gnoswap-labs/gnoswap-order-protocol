package harness

import (
	u256 "gno.land/p/gnoswap/uint256/v1"
)

// Order is the model of one DCA order. Filetests read its fields; only the
// harness changes them.
type Order struct {
	ID       uint64
	Owner    address
	GroupID  string
	Ape      int64 // amountPerExecution
	Start    uint64
	End      uint64
	Released uint64 // last round of the last released execution log
	Rate     int64  // execution fee rate snapshotted at creation, bps
	Paid     int64  // output paid to the owner, net of the execution fee
	Fee      int64  // execution fee charged on its payouts
	Refunded int64  // input refunded by CancelOrder
	Settled  int64  // payouts that moved the debt
	FloorSum int64  // sum of floor(out * ape / in) over its executed rounds
	Rounds   int64  // executed rounds it took part in
	Active   bool

	debt *u256.Uint
}

// Group is the model of one DCA group.
type Group struct {
	ID          string
	InputToken  string
	OutputToken string
	Interval    int64
	SlotOffset  int64
	Round       uint64
	Next        int64 // nextExecutionTimestamp
	TotalOut    int64 // executedAmountOut credited to orders, before their execution fees
	LastIn      int64
	LastOut     int64
	Orders      []*Order

	accs []*u256.Uint // accs[r]: accumulator after round r
}

var (
	groups    = map[string]*Group{}
	groupList = []*Group{}
	orders    = map[uint64]*Order{}
	orderList = []*Order{}

	pendingPF           = map[string]int64{} // DCA pending execution fee by token
	paid                = map[string]int64{} // output paid to owners by token
	charged             = map[string]int64{} // execution fee charged on payouts by token
	forwarded           = map[string]int64{} // execution fee sent to protocol_fee by token
	pfHalted            = false
	tokens              = []string{FooPath, BarPath}
	executionRate int64 = 15 // the deployment default
	gapRate       int64 = 5000
	maxClaimBatch int64 = 50
	q128                = u256.Zero().Lsh(u256.One(), 128)
)

// ModelGroup returns the model of a group.
func ModelGroup(groupID string) *Group {
	g := groups[groupID]
	if g == nil {
		panic("harness: unknown group " + groupID)
	}

	return g
}

// Orders returns every modeled order, in creation order.
func Orders() []*Order { return orderList }

// OrderOf returns the model of an order.
func OrderOf(orderID uint64) *Order {
	o := orders[orderID]
	if o == nil {
		panic("harness: unknown order")
	}

	return o
}

// PendingExecutionFee returns the modeled DCA pending execution fee of a token.
func PendingExecutionFee(token string) int64 { return pendingPF[token] }

// TotalPaid returns the output paid to owners in a token.
func TotalPaid(token string) int64 { return paid[token] }

// TotalCharged returns the execution fee payouts charged in a token.
func TotalCharged(token string) int64 { return charged[token] }

// TotalForwarded returns the execution fee sent to protocol_fee in a token.
func TotalForwarded(token string) int64 { return forwarded[token] }

// OrderAmount is the input of the group's next round.
func (g *Group) OrderAmount() int64 {
	sum := int64(0)

	for _, o := range g.Orders {
		if o.Active && o.End > g.Round {
			sum += o.Ape
		}
	}

	return sum
}

// MaxRate is the highest execution fee rate of the orders the next round
// sells, 0 when none does.
func (g *Group) MaxRate() int64 {
	rate := int64(0)

	for _, o := range g.Orders {
		if o.Active && o.End > g.Round && o.Rate > rate {
			rate = o.Rate
		}
	}

	return rate
}

// MinOrderOut is the least output, net of its own execution fee rate, any
// order the next round sells is credited when the round swaps amountIn for
// swapOut: what the round's per-order check compares with minOrderAmountOut.
// It is 0 when no order sells.
func (g *Group) MinOrderOut(amountIn int64, swapOut int64) int64 {
	if amountIn <= 0 {
		return 0
	}

	perAmount := u256.MulDiv(u256.NewUint(uint64(swapOut)), q128, u256.NewUint(uint64(amountIn)))
	least := int64(-1)

	for _, o := range g.Orders {
		if !o.Active || o.End <= g.Round {
			continue
		}

		gross := u256.MulDiv(perAmount, u256.NewUint(uint64(o.Ape)), q128)
		net := int64(u256.MulDiv(gross, u256.NewUint(uint64(BPS-o.Rate)), u256.NewUint(uint64(BPS))).Uint64())

		if least < 0 || net < least {
			least = net
		}
	}

	if least < 0 {
		return 0
	}

	return least
}

// ActiveCount is the number of unfinalized orders.
func (g *Group) ActiveCount() int64 {
	n := int64(0)

	for _, o := range g.Orders {
		if o.Active {
			n++
		}
	}

	return n
}

// Acc returns the accumulator after the latest round.
func (g *Group) Acc() *u256.Uint { return g.accs[g.Round].Clone() }

// Ended reports whether every round of the order executed.
func (o *Order) Ended() bool { return ModelGroup(o.GroupID).Round >= o.End }

// OwedGross is the output the order accrued since its last payout,
// before its execution fee.
func (o *Order) OwedGross() int64 {
	diff := u256.Zero().Sub(o.endAcc(), o.debt)
	return int64(u256.MulDiv(diff, u256.NewUint(uint64(o.Ape)), q128).Uint64())
}

// OwedFee is the execution fee the order's next payout charges: the fee of
// its lifetime gross output less the fee already charged.
func (o *Order) OwedFee() int64 {
	return feeOf(o.Paid+o.Fee+o.OwedGross(), o.Rate) - o.Fee
}

// Owed is the output the order can claim now, net of its execution fee.
func (o *Order) Owed() int64 { return o.OwedGross() - o.OwedFee() }

// feeOf is floor(amount * rate / 10000), the fee of a lifetime gross output.
func feeOf(amount int64, rate int64) int64 {
	return int64(u256.MulDiv(u256.NewUint(uint64(amount)), u256.NewUint(uint64(rate)), u256.NewUint(uint64(BPS))).Uint64())
}

// Debt returns the modeled debt.
func (o *Order) Debt() *u256.Uint { return o.debt.Clone() }

// LogRounds is the number of rounds one execution log covers
// (pdca.ExecutionLogRoundCount).
const LogRounds uint64 = 3

// LogBlock is the round range of one modeled execution log.
type LogBlock struct{ First, Last uint64 }

// Logs returns the order's unreleased logs: blocks of three rounds from the
// first unreleased round, the last block ending at the order's end round.
func (o *Order) Logs() []LogBlock {
	blocks := []LogBlock{}

	for first := o.Released + 1; first <= o.End; {
		last := lastRoundOfLog(first, o.End)
		blocks = append(blocks, LogBlock{first, last})
		first = last + 1
	}

	return blocks
}

// LogCount is the number of unreleased execution logs.
func (o *Order) LogCount() int64 { return int64(len(o.Logs())) }

func lastRoundOfLog(first uint64, end uint64) uint64 {
	if end-first < LogRounds {
		return end
	}

	return first + LogRounds - 1
}

func (o *Order) endAcc() *u256.Uint {
	g := ModelGroup(o.GroupID)
	if g.Round < o.End {
		return g.accs[g.Round]
	}

	return g.accs[o.End]
}

// releaseLogs releases the order's logs whose rounds all executed, as every
// claim path does: a log one or two rounds into its block stays.
func (o *Order) releaseLogs() {
	executed := ModelGroup(o.GroupID).Round
	if executed > o.End {
		executed = o.End
	}

	for _, b := range o.Logs() {
		if b.Last > executed {
			break
		}

		o.Released = b.Last
	}
}

// settle books a payout: the net output to the owner and the execution fee
// kept pending. It returns the net output. A finished order's debt moves to
// its end accumulator; an active order's debt moves by gross * 2^128 / ape,
// rounded up, so the remainder below one unit stays owed.
func (o *Order) settle(isFinished bool) int64 {
	gross := o.OwedGross()
	fee := o.OwedFee()
	amount := gross - fee
	token := ModelGroup(o.GroupID).OutputToken

	if isFinished {
		o.debt = o.endAcc().Clone()
	} else {
		settled := u256.MulDivRoundingUp(u256.NewUint(uint64(gross)), q128, u256.NewUint(uint64(o.Ape)))
		o.debt = u256.Zero().Add(o.debt, settled)
	}

	o.Paid += amount
	o.Fee += fee
	o.Settled++
	paid[token] += amount
	charged[token] += fee
	pendingPF[token] += fee

	return amount
}

// pay applies Claim to the model: it returns the amount paid and whether
// the order was paid or completed.
func (o *Order) pay() (int64, bool) {
	isAccrued := o.OwedGross() > 0
	isEnded := o.Ended()

	o.releaseLogs()

	if !isAccrued && !isEnded {
		return 0, false
	}

	amount := o.settle(isEnded)

	if isEnded {
		o.finalize()
	}

	return amount, true
}

func (o *Order) finalize() {
	o.Active = false
	o.Released = o.End
}

func ceilDiv(a int64, b int64) int64 { return (a + b - 1) / b }

// firstSlot is the first slot of interval/slotOffset at or after now.
func firstSlot(now int64, interval int64, slotOffset int64) int64 {
	return now + (slotOffset-now%interval+interval)%interval
}

// nextSlot is the next round time after a round scheduled at scheduled ran
// at now, at least the execution gap later.
func nextSlot(scheduled int64, now int64, interval int64) int64 {
	gap := ceilDiv(interval*gapRate, BPS)
	after := now

	if gap > 1 {
		after = now + gap - 1
	}

	if after < scheduled {
		return scheduled + interval
	}

	return scheduled + ((after-scheduled)/interval+1)*interval
}
