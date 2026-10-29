package scenarios

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/environment"
)

const (
	errNotOrderOwner     = "[GNOSWAP-ORDER-DCA-008]"
	errRouterSlippage    = "[GNOSWAP-ROUTER-001]"
	errRouterNoLiquidity = "[GNOSWAP-ROUTER-020]"

	msgRoundFailed = "round attempt failed; the scheduler retries it"

	blockTimeLagSeconds = 2
)

func saveJSON(path string, value any) error {
	data, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return fmt.Errorf("encode E2E report: %w", err)
	}
	return environment.WriteAtomicFile(path, append(data, '\n'), 0o600)
}

func readTransactions(path string) ([]chainclient.TxResult, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read transaction receipts %q: %w", path, err)
	}
	var transactions []chainclient.TxResult
	if err := json.Unmarshal(data, &transactions); err != nil {
		return nil, fmt.Errorf("decode transaction receipts %q: %w", path, err)
	}
	return transactions, nil
}

func requireDelta(label string, before, after, expected int64) error {
	if after-before != expected {
		return fmt.Errorf("%s changed by %d, expected %d (before=%d after=%d)", label, after-before, expected, before, after)
	}
	return nil
}

// requireDeltas compares every token of two balance snapshots.
func requireDeltas(label string, before, after, expected chainclient.Balances) error {
	for _, token := range []string{chainclient.FooToken, chainclient.BarToken, chainclient.BazToken} {
		if err := requireDelta(label+" "+tokenSymbol(token), before.Of(token), after.Of(token), expected.Of(token)); err != nil {
			return err
		}
	}
	return nil
}

func add(balances *chainclient.Balances, token string, amount int64) {
	switch token {
	case chainclient.FooToken:
		balances.Foo += amount
	case chainclient.BarToken:
		balances.Bar += amount
	case chainclient.BazToken:
		balances.Baz += amount
	default:
		panic("unknown E2E token " + token)
	}
}

// requireClosed checks that orders left every index and their groups hold
// no order amount.
func (h *harness) requireClosed(orders []trackedOrder) error {
	for _, order := range orders {
		state, err := h.order(order.id)
		if err != nil {
			return err
		}
		if state != nil {
			return fmt.Errorf("order %d is still stored after it closed: %+v", order.id, state)
		}
		group, err := h.group(order.spec.groupID())
		if err != nil {
			return err
		}
		if group.OrderAmount != 0 || group.ActiveOrderCount != 0 {
			return fmt.Errorf("group %s still holds order amount %d of %d orders", group.ID, group.OrderAmount, group.ActiveOrderCount)
		}
	}
	for _, owner := range []string{h.accounts.Alice, h.accounts.Bob} {
		var index struct {
			OrderIDs []uint64 `json:"orderIds"`
		}
		if err := h.admin.MustQuery("owner/"+owner, &index); err != nil {
			return err
		}
		if len(index.OrderIDs) != 0 {
			return fmt.Errorf("owner %s still indexes orders %v", owner, index.OrderIDs)
		}
	}
	return nil
}

// requireCleanCustody checks that the realm left no allowance to the router
// or the protocol fee realm and holds no pending execution fee.
func requireCleanCustody(custody chainclient.Custody) error {
	zero := chainclient.Balances{}
	if custody.RouterAllowances != zero || custody.ProtocolFeeAllowances != zero || custody.PendingExecutionFees != zero {
		return fmt.Errorf("DCA custody keeps allowances or pending fees: router=%+v protocolFee=%+v pending=%+v",
			custody.RouterAllowances, custody.ProtocolFeeAllowances, custody.PendingExecutionFees)
	}
	return nil
}

// settle verifies the rounds and orders observed in a scenario and returns
// what each owner and the realm should hold relative to the start.
type settlement struct {
	Rounds   map[string][]roundRecord `json:"rounds"`
	Outcomes map[uint64]orderOutcome  `json:"outcomes"`
	owners   map[string]chainclient.Balances
	custody  chainclient.Balances
	fees     chainclient.Balances
}

func (h *harness) settle(orders []trackedOrder, executor string) (settlement, error) {
	// Every transaction a polling keeper logged is evidence, including
	// rounds and claims the scenario did not wait for explicitly.
	for _, keeper := range h.keepers {
		for _, event := range keeper.Events() {
			if hash := event.String("tx"); hash != "" {
				if _, err := h.observe(hash); err != nil {
					return settlement{}, err
				}
			}
		}
	}
	receipts := h.sortedReceipts()
	rounds, err := collectRounds(receipts)
	if err != nil {
		return settlement{}, err
	}
	s := settlement{Rounds: rounds, Outcomes: map[uint64]orderOutcome{}, owners: map[string]chainclient.Balances{}}
	specs := map[string]orderSpec{}
	for _, order := range orders {
		specs[order.spec.groupID()] = order.spec
	}
	for id, spec := range specs {
		if err := verifyRounds(h.info, spec, rounds[id], executor); err != nil {
			return s, err
		}
		for _, r := range rounds[id] {
			add(&s.custody, spec.inputToken, -r.ExecutedAmountIn)
			add(&s.custody, spec.outputToken, r.ExecutedAmountOut)
			add(&s.fees, spec.outputToken, r.ExecutionFee)
		}
	}
	for _, order := range orders {
		outcome, err := verifyOrder(order, rounds[order.spec.groupID()], receipts)
		if err != nil {
			return s, err
		}
		s.Outcomes[order.id] = outcome
		owner := s.owners[order.owner]
		add(&owner, order.spec.inputToken, -order.spec.deposit()+outcome.Refunded)
		add(&owner, order.spec.outputToken, outcome.Claimed)
		s.owners[order.owner] = owner
		add(&s.custody, order.spec.inputToken, order.spec.deposit()-outcome.Refunded)
		add(&s.custody, order.spec.outputToken, -outcome.Claimed)
	}
	return s, nil
}

// requireRoundAmounts checks the order amount each round sold.
func requireRoundAmounts(rounds []roundRecord, groupID string, amounts ...int64) error {
	if len(rounds) != len(amounts) {
		return fmt.Errorf("group %s ran %d rounds, expected %d", groupID, len(rounds), len(amounts))
	}
	for index, amount := range amounts {
		if rounds[index].ExecutedAmountIn != amount {
			return fmt.Errorf("group %s round %d sold %d, expected %d", groupID, index+1, rounds[index].ExecutedAmountIn, amount)
		}
	}
	return nil
}

// requireNoKeeperFailures fails on any failed round or claim the polling
// keeper logged.
func requireNoKeeperFailures(keeper *environment.KeeperProcess) error {
	for _, event := range keeper.Events() {
		switch event.Msg {
		case msgRoundFailed, "claim group orders failed; the scheduler retries it", "queue claim job failed; the scheduler queues it",
			"dropping queue message", "worker failed; stopping", "scan incomplete":
			return fmt.Errorf("keeper logged %q: %v", event.Msg, event.Fields)
		}
		if event.Level == "ERROR" {
			return fmt.Errorf("keeper logged an error: %v", event.Fields)
		}
	}
	return nil
}

func countEvents(events []environment.KeeperEvent, msg string, fields map[string]string) int {
	count := 0
	for _, event := range events {
		if event.Msg != msg {
			continue
		}
		matched := true
		for key, value := range fields {
			if event.String(key) != value {
				matched = false
			}
		}
		if matched {
			count++
		}
	}
	return count
}

func lastEvent(events []environment.KeeperEvent, msg string) environment.KeeperEvent {
	for index := len(events) - 1; index >= 0; index-- {
		if events[index].Msg == msg {
			return events[index]
		}
	}
	return environment.KeeperEvent{}
}

// executedRounds maps each group to the keeper's "round executed" record.
func executedRounds(events []environment.KeeperEvent) map[string]environment.KeeperEvent {
	executed := map[string]environment.KeeperEvent{}
	for _, event := range events {
		if event.Msg == "round executed" {
			executed[event.String("group")] = event
		}
	}
	return executed
}

// requireExecutionWindow checks the keeper's randomized execution time for
// every round it ran: it drew a time in [slot+delay-early, slot+delay+late]
// and the round's block time is not before that draw. A round halted past
// its window keeps the drawn time and simply runs later.
func requireExecutionWindow(keeper *environment.KeeperProcess, rounds map[string][]roundRecord) ([]int64, error) {
	var offsets []int64
	for _, event := range keeper.Events() {
		if event.Msg != "round executed" {
			continue
		}
		groupRounds := rounds[event.String("group")]
		round := event.Int("round")
		if round < 1 || int(round) > len(groupRounds) {
			return nil, fmt.Errorf("keeper logged round %d of %s, which no receipt shows", round, event.String("group"))
		}
		r := groupRounds[round-1]
		drawn, err := time.Parse(time.RFC3339, event.String("scheduledAt"))
		if err != nil {
			return nil, fmt.Errorf("keeper round %d of %s has no execution time: %w", round, r.GroupID, err)
		}
		offset := drawn.Unix() - r.Scheduled
		if offset < environment.ExecutionDelaySeconds-environment.ExecutionEarlySeconds ||
			offset > environment.ExecutionDelaySeconds+environment.ExecutionLateSeconds {
			return nil, fmt.Errorf("keeper drew round %d of %s at slot%+ds, outside [%+d, %+d]", round, r.GroupID, offset,
				environment.ExecutionDelaySeconds-environment.ExecutionEarlySeconds, environment.ExecutionDelaySeconds+environment.ExecutionLateSeconds)
		}
		// The keeper sends once wall time reaches the drawn time; a block's
		// time is its predecessor's commit time, so it may read up to a
		// block earlier.
		if r.Executed < drawn.Unix()-blockTimeLagSeconds {
			return nil, fmt.Errorf("round %d of %s ran at block time %d, before the drawn time %d", round, r.GroupID, r.Executed, drawn.Unix())
		}
		offsets = append(offsets, offset)
	}
	return offsets, nil
}

// requireOwnTransactions checks that every round went out in a transaction
// of its own.
func requireOwnTransactions(rounds map[string][]roundRecord) error {
	seen := map[string]string{}
	for groupID, groupRounds := range rounds {
		for _, r := range groupRounds {
			if other, ok := seen[r.TxHash]; ok {
				return fmt.Errorf("round %d of %s shared transaction %s with %s", r.Round, groupID, r.TxHash, other)
			}
			seen[r.TxHash] = fmt.Sprintf("round %d of %s", r.Round, groupID)
		}
	}
	return nil
}

func formatUint(value uint64) string { return strconv.FormatUint(value, 10) }

// balanceSnapshot is the token holdings a scenario settles against.
type balanceSnapshot struct {
	Alice       chainclient.Balances `json:"alice"`
	Bob         chainclient.Balances `json:"bob"`
	DCA         chainclient.Balances `json:"dca"`
	ProtocolFee chainclient.Balances `json:"protocolFee"`
}

func (h *harness) snapshot() (balanceSnapshot, error) {
	var s balanceSnapshot
	for _, entry := range []struct {
		addr string
		dest *chainclient.Balances
	}{{h.accounts.Alice, &s.Alice}, {h.accounts.Bob, &s.Bob}, {h.info.DCAAddress, &s.DCA}, {h.info.ProtocolFeeAddress, &s.ProtocolFee}} {
		balances, err := h.balances(entry.addr)
		if err != nil {
			return s, err
		}
		*entry.dest = balances
	}
	return s, nil
}

// requireSettled checks that owners received exactly their replayed
// payouts and refunds, the realm kept exactly the unpaid remainder, and the
// protocol fee realm received at least every execution fee (the router's
// own swap fee goes there too).
func (h *harness) requireSettled(before, after balanceSnapshot, s settlement) error {
	if err := requireDeltas("Alice", before.Alice, after.Alice, s.owners[h.accounts.Alice]); err != nil {
		return err
	}
	if err := requireDeltas("Bob", before.Bob, after.Bob, s.owners[h.accounts.Bob]); err != nil {
		return err
	}
	if err := requireDeltas("DCA custody", before.DCA, after.DCA, s.custody); err != nil {
		return err
	}
	for _, token := range []string{chainclient.FooToken, chainclient.BarToken, chainclient.BazToken} {
		dust := after.DCA.Of(token) - before.DCA.Of(token)
		if dust < 0 || dust > int64(len(s.Outcomes))*4 {
			return fmt.Errorf("DCA realm keeps %d %s after every order closed; expected only payout rounding dust", dust, tokenSymbol(token))
		}
		if delta := after.ProtocolFee.Of(token) - before.ProtocolFee.Of(token); delta < s.fees.Of(token) {
			return fmt.Errorf("protocol fee realm received %d %s, less than the %d execution fees", delta, tokenSymbol(token), s.fees.Of(token))
		}
	}
	custody, err := h.custody()
	if err != nil {
		return err
	}
	return requireCleanCustody(custody)
}
