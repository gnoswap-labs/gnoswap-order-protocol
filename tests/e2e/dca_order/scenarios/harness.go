package scenarios

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
	"github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/environment"
)

const (
	errNotExecutable = "[GNOSWAP-ORDER-DCA-010]"
	errNotKeeper     = "[GNOSWAP-ORDER-DCA-025]"
	errHalted        = "[GNOSWAP-ORDER-DCA-031]"
	minute           = int64(60)
)

// harness is one scenario's view of its isolated chain: signers, the
// external keeper binary, and every receipt the scenario observed.
type harness struct {
	remote       string
	state        string
	keeperBinary string
	accounts     environment.Accounts
	info         chainclient.Info
	admin        *chainclient.Chain
	alice        *chainclient.Chain
	bob          *chainclient.Chain
	rival        *chainclient.Chain

	mu           sync.Mutex
	transactions []chainclient.TxResult
	seen         map[string]bool
	keepers      []*environment.KeeperProcess
	onceRuns     int
}

func newHarness(remote, state, keeperBinary string) (*harness, error) {
	accounts, err := environment.ReadAccounts(state)
	if err != nil {
		return nil, err
	}
	setup, err := readTransactions(filepath.Join(state, "setup-transactions.json"))
	if err != nil {
		return nil, err
	}
	h := &harness{remote: remote, state: state, keeperBinary: keeperBinary, accounts: accounts, seen: map[string]bool{}}
	opened := []*chainclient.Chain{}
	open := func(key, home, expected string) (*chainclient.Chain, error) {
		signer, err := chainclient.New(remote, home, key)
		if err != nil {
			return nil, fmt.Errorf("open %s signer: %w", key, err)
		}
		opened = append(opened, signer)
		if expected != "" && signer.Address.String() != expected {
			return nil, fmt.Errorf("%s signer %s does not match isolated account %s", key, signer.Address, expected)
		}
		if err := signer.CheckChain(); err != nil {
			return nil, err
		}
		return signer, nil
	}
	keys := filepath.Join(state, "keys")
	if h.admin, err = open("test1", "", ""); err == nil {
		if h.alice, err = open("alice", keys, accounts.Alice); err == nil {
			if h.bob, err = open("bob", keys, accounts.Bob); err == nil {
				h.rival, err = open("rival", keys, accounts.Rival)
			}
		}
	}
	if err != nil {
		for _, signer := range opened {
			_ = signer.Close()
		}
		return nil, err
	}
	if err := h.admin.MustQuery("info", &h.info); err != nil {
		h.close()
		return nil, err
	}
	for _, tx := range setup {
		h.record(tx)
	}
	return h, nil
}

func (h *harness) close() error {
	var errs []error
	for _, keeper := range h.keepers {
		errs = append(errs, keeper.Stop())
	}
	for _, signer := range []*chainclient.Chain{h.admin, h.alice, h.bob, h.rival} {
		_ = signer.Close()
	}
	return errors.Join(errs...)
}

func (h *harness) record(tx chainclient.TxResult) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if tx.TxHash != "" && h.seen[tx.TxHash] {
		return
	}
	if tx.TxHash != "" {
		h.seen[tx.TxHash] = true
	}
	h.transactions = append(h.transactions, tx)
}

func (h *harness) receipts() []chainclient.TxResult {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]chainclient.TxResult(nil), h.transactions...)
}

// observe fetches a transaction another process (the keeper) committed
// and records it as evidence.
func (h *harness) observe(hash string) (chainclient.TxResult, error) {
	h.mu.Lock()
	for _, tx := range h.transactions {
		if strings.EqualFold(tx.TxHash, hash) {
			h.mu.Unlock()
			return tx, nil
		}
	}
	h.mu.Unlock()
	tx, err := h.admin.TxEvents(hash)
	if err != nil {
		return tx, err
	}
	tx.Operation = "keeper tx"
	tx.Signer = h.accounts.Keeper
	h.record(tx)
	return tx, nil
}

// call commits a successful transaction.
func (h *harness) call(signer *chainclient.Chain, operation, pkg, function string, args ...string) (chainclient.TxResult, error) {
	tx, err := signer.Call(pkg, function, args...)
	tx.Operation = operation
	h.record(tx)
	if err != nil {
		return tx, fmt.Errorf("%s: %w", operation, err)
	}
	return tx, nil
}

// callRejected commits a transaction that must fail with code.
func (h *harness) callRejected(signer *chainclient.Chain, operation, code, pkg, function string, args ...string) (chainclient.TxResult, error) {
	tx, err := signer.CallReceipt(pkg, function, args...)
	tx.Operation = operation
	h.record(tx)
	if err != nil {
		return tx, fmt.Errorf("%s: %w", operation, err)
	}
	if tx.Success {
		return tx, fmt.Errorf("%s succeeded, expected %s", operation, code)
	}
	if !strings.Contains(tx.Log, code) {
		return tx, fmt.Errorf("%s failed without %s: %s", operation, code, tx.Log)
	}
	return tx, nil
}

func (h *harness) now() (int64, error) {
	var info chainclient.Info
	if err := h.admin.MustQuery("info", &info); err != nil {
		return 0, err
	}
	return info.Now, nil
}

func (h *harness) group(id string) (chainclient.Group, error) {
	var group chainclient.Group
	found, err := h.admin.Query("group/"+id, &group)
	if err == nil && !found {
		err = fmt.Errorf("group %s does not exist", id)
	}
	return group, err
}

// order returns an active order, or nil once it is deleted.
func (h *harness) order(id uint64) (*chainclient.Order, error) {
	var order chainclient.Order
	found, err := h.admin.Query("order/"+strconv.FormatUint(id, 10), &order)
	if err != nil || !found {
		return nil, err
	}
	return &order, nil
}

func (h *harness) balances(addr string) (chainclient.Balances, error) {
	var balances chainclient.Balances
	return balances, h.admin.MustQuery("balances/"+addr, &balances)
}

func (h *harness) custody() (chainclient.Custody, error) {
	var custody chainclient.Custody
	return custody, h.admin.MustQuery("custody", &custody)
}

func (h *harness) quote(groupID string) (chainclient.Quote, error) {
	var quote chainclient.Quote
	found, err := h.admin.Query("quote/"+groupID, &quote)
	if err == nil && !found {
		err = fmt.Errorf("group %s has no quote", groupID)
	}
	return quote, err
}

func (h *harness) executable() ([]string, error) {
	var executable chainclient.Executable
	return executable.Groups, h.admin.MustQuery("executable", &executable)
}

func (h *harness) sequence(addr string) (uint64, error) {
	return h.admin.Sequence(addr)
}

// waitChainTime waits until the latest block time reaches target. Block
// time, not wall time, decides whether a round is due.
func (h *harness) waitChainTime(ctx context.Context, target int64) error {
	now, err := h.now()
	if err != nil {
		return err
	}
	deadline := time.Now().Add(time.Duration(max(target-now, 0)+30) * time.Second)
	for now < target {
		if time.Now().After(deadline) {
			return fmt.Errorf("chain time %d did not reach %d", now, target)
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(500 * time.Millisecond):
		}
		if now, err = h.now(); err != nil {
			return err
		}
	}
	return nil
}

// waitRound waits until a group has executed round.
func (h *harness) waitRound(ctx context.Context, groupID string, round uint64, timeout time.Duration) (chainclient.Group, error) {
	deadline := time.Now().Add(timeout)
	for {
		group, err := h.group(groupID)
		if err != nil {
			return group, err
		}
		if group.Round >= round {
			return group, nil
		}
		if time.Now().After(deadline) {
			return group, fmt.Errorf("group %s stayed at round %d, waiting for round %d", groupID, group.Round, round)
		}
		select {
		case <-ctx.Done():
			return group, ctx.Err()
		case <-time.After(500 * time.Millisecond):
		}
	}
}

// startKeeper starts the external DCA keeper in its polling mode.
func (h *harness) startKeeper(ctx context.Context) (*environment.KeeperProcess, error) {
	keeper, err := environment.StartKeeper(ctx, h.keeperBinary, h.remote, h.state, environment.KeeperOptions{Name: "keeper", Signer: "keeper"})
	if err != nil {
		return nil, err
	}
	h.keepers = append(h.keepers, keeper)
	if _, err := keeper.WaitFor(ctx, time.Minute, "a passed preflight", func(e environment.KeeperEvent) bool {
		return e.Msg == "dca-keeper starting"
	}); err != nil {
		return nil, err
	}
	return keeper, nil
}

// keeperOnce runs one keeper scan with the given signer and overrides.
func (h *harness) keeperOnce(ctx context.Context, signer string, env map[string]string) ([]environment.KeeperEvent, error, error) {
	h.mu.Lock()
	h.onceRuns++
	name := fmt.Sprintf("keeper-once-%02d", h.onceRuns)
	h.mu.Unlock()
	events, exitErr, err := environment.RunKeeperOnce(ctx, h.keeperBinary, h.remote, h.state,
		environment.KeeperOptions{Name: name, Signer: signer, Env: env})
	if err != nil {
		return events, exitErr, err
	}
	for _, event := range events {
		if hash := event.String("tx"); hash != "" {
			if _, err := h.observe(hash); err != nil {
				return events, exitErr, err
			}
		}
	}
	return events, exitErr, nil
}

// keeperRound waits for the polling keeper to log a group's round and
// returns the committed transaction that ran it.
func (h *harness) keeperRound(ctx context.Context, keeper *environment.KeeperProcess, groupID string, round uint64, timeout time.Duration) (chainclient.TxResult, environment.KeeperEvent, error) {
	event, err := keeper.WaitFor(ctx, timeout, fmt.Sprintf("round %d of %s", round, groupID), func(e environment.KeeperEvent) bool {
		return e.Msg == "round executed" && e.String("group") == groupID && e.Int("round") == int64(round)
	})
	if err != nil {
		return chainclient.TxResult{}, event, err
	}
	tx, err := h.observe(event.String("tx"))
	return tx, event, err
}

// keeperClaim waits for the polling keeper to claim a group right after
// the round committed in afterRoundTx, and records the claim transaction.
func (h *harness) keeperClaim(ctx context.Context, keeper *environment.KeeperProcess, groupID string, afterRoundTx string, timeout time.Duration) (chainclient.TxResult, error) {
	event, err := keeper.WaitLog(ctx, timeout, "a claim of "+groupID+" after tx "+afterRoundTx, func(events []environment.KeeperEvent) (environment.KeeperEvent, bool) {
		roundSeen := false
		for _, e := range events {
			if e.Msg == "round executed" && e.String("tx") == afterRoundTx {
				roundSeen = true
			}
			if roundSeen && e.Msg == "group orders claimed" && e.String("group") == groupID {
				return e, true
			}
		}
		return environment.KeeperEvent{}, false
	})
	if err != nil {
		return chainclient.TxResult{}, err
	}
	return h.observe(event.String("tx"))
}

// createOrder creates an order and returns its ID from DCAOrderCreated.
func (h *harness) createOrder(owner *chainclient.Chain, spec orderSpec) (trackedOrder, error) {
	operation := fmt.Sprintf("%s creates %s", owner.Name, spec)
	tx, err := h.call(owner, operation, chainclient.DCAPath, "CreateOrder", spec.args()...)
	if err != nil {
		return trackedOrder{}, err
	}
	created := tx.EventsOf("DCAOrderCreated")
	if len(created) != 1 || created[0]["owner"] != owner.Address.String() || created[0]["groupId"] != spec.groupID() {
		return trackedOrder{}, fmt.Errorf("%s: unexpected DCAOrderCreated events %v", operation, created)
	}
	id, err := strconv.ParseUint(created[0]["orderId"], 10, 64)
	if err != nil {
		return trackedOrder{}, fmt.Errorf("%s: order id: %w", operation, err)
	}
	if created[0]["amountPerExecution"] != strconv.FormatInt(spec.amountPerExecution, 10) ||
		created[0]["executionCount"] != strconv.FormatInt(spec.executionCount, 10) ||
		created[0]["depositAmount"] != strconv.FormatInt(spec.amountPerExecution*spec.executionCount, 10) {
		return trackedOrder{}, fmt.Errorf("%s: DCAOrderCreated does not match the submitted terms: %v", operation, created[0])
	}
	startRound, _ := strconv.ParseUint(created[0]["startRound"], 10, 64)
	return trackedOrder{id: id, owner: owner.Address.String(), spec: spec, startRound: startRound, debtX128: created[0]["debtX128"]}, nil
}

// sortedReceipts returns the receipts in commit order.
func (h *harness) sortedReceipts() []chainclient.TxResult {
	receipts := h.receipts()
	sort.SliceStable(receipts, func(i, j int) bool { return receipts[i].Height < receipts[j].Height })
	return receipts
}
