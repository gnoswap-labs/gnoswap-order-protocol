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
	Released uint64 // last round whose execution log was released
	Paid     int64  // output paid to the owner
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
	TotalOut    int64 // executedAmountOut credited to orders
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

	creationFees  = map[string]int64{} // pending creation fees by token
	pendingPF     = map[string]int64{} // DCA pending protocol fee by token
	routerPendPF  = map[string]int64{} // router pending fee by token
	paid          = map[string]int64{} // output paid to owners by token
	withdrawnFees = map[string]int64{}
	pfHalted      = false
	tokens        = []string{FooPath, BarPath}
	creationRate  int64
	executionRate int64
	protocolRate  int64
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

// CreationFees returns the modeled pending creation fee of a token.
func CreationFees(token string) int64 { return creationFees[token] }

// WithdrawnCreationFees returns the creation fee withdrawn through the harness.
func WithdrawnCreationFees(token string) int64 { return withdrawnFees[token] }

// PendingProtocolFee returns the modeled DCA pending protocol fee of a token.
func PendingProtocolFee(token string) int64 { return pendingPF[token] }

// RouterPendingFee returns the modeled router pending fee of a token.
func RouterPendingFee(token string) int64 { return routerPendPF[token] }

// TotalPaid returns the output paid to owners in a token.
func TotalPaid(token string) int64 { return paid[token] }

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

// Owed is the output the order can claim now.
func (o *Order) Owed() int64 {
	diff := u256.Zero().Sub(o.endAcc(), o.debt)
	return int64(u256.MulDiv(diff, u256.NewUint(uint64(o.Ape)), q128).Uint64())
}

// Debt returns the modeled debt.
func (o *Order) Debt() *u256.Uint { return o.debt.Clone() }

// LogCount is the number of unreleased execution logs.
func (o *Order) LogCount() int64 { return int64(o.End - o.Released) }

func (o *Order) endAcc() *u256.Uint {
	g := ModelGroup(o.GroupID)
	if g.Round < o.End {
		return g.accs[g.Round]
	}

	return g.accs[o.End]
}

// releaseLogs releases the order's logs of executed rounds, as every claim
// path does.
func (o *Order) releaseLogs() {
	executed := ModelGroup(o.GroupID).Round
	if executed > o.End {
		executed = o.End
	}

	if executed > o.Released {
		o.Released = executed
	}
}

// settle moves the debt to the end accumulator and books a payout.
func (o *Order) settle(amount int64) {
	o.debt = o.endAcc().Clone()
	o.Paid += amount
	o.Settled++
	paid[ModelGroup(o.GroupID).OutputToken] += amount
}

// pay applies Claim to the model: it returns the amount paid and whether
// the order was paid or completed.
func (o *Order) pay() (int64, bool) {
	amount := o.Owed()
	isEnded := o.Ended()

	o.releaseLogs()

	if amount == 0 && !isEnded {
		return 0, false
	}

	o.settle(amount)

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
