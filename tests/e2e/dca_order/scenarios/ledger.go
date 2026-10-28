package scenarios

import (
	"fmt"
	"math/big"
	"strconv"
	"strings"

	chainclient "github.com/gnoswap-labs/gnoswap-order-protocol/tests/e2e/dca_order/internal/chain"
)

var q128 = new(big.Int).Lsh(big.NewInt(1), 128)

// orderSpec names the CreateOrder terms of a scenario order.
type orderSpec struct {
	inputToken         string
	outputToken        string
	interval           int64
	slotOffset         int64
	amountPerExecution int64
	executionCount     int64
}

func (s orderSpec) groupID() string {
	return groupID(s.inputToken, s.outputToken, s.interval, s.slotOffset)
}

func (s orderSpec) deposit() int64 { return s.amountPerExecution * s.executionCount }

func (s orderSpec) args() []string {
	return []string{
		s.inputToken, s.outputToken,
		strconv.FormatInt(s.interval, 10), strconv.FormatInt(s.slotOffset, 10),
		strconv.FormatInt(s.amountPerExecution, 10), strconv.FormatInt(s.executionCount, 10),
	}
}

func (s orderSpec) String() string {
	return fmt.Sprintf("%s->%s %dx%d every %ds@%d", tokenSymbol(s.inputToken), tokenSymbol(s.outputToken),
		s.amountPerExecution, s.executionCount, s.interval, s.slotOffset)
}

func groupID(inputToken, outputToken string, interval, slotOffset int64) string {
	return fmt.Sprintf("%s:%s:%d:%d", inputToken, outputToken, interval, slotOffset)
}

func tokenSymbol(token string) string {
	return token[strings.LastIndex(token, ".")+1:]
}

// trackedOrder is a created order and the accumulator debt it started with.
type trackedOrder struct {
	id         uint64
	owner      string
	spec       orderSpec
	startRound uint64
	debtX128   string
}

func (o trackedOrder) endRound() uint64 { return o.startRound + uint64(o.spec.executionCount) }

// roundRecord is one DCAGroupExecuted event and its fee collection.
type roundRecord struct {
	GroupID           string `json:"groupId"`
	Round             uint64 `json:"round"`
	PoolPath          string `json:"poolPath"`
	ExecutedAmountIn  int64  `json:"executedAmountIn"`
	SwapAmountOut     int64  `json:"swapAmountOut"`
	ExecutionFee      int64  `json:"executionFeeAmount"`
	ExecutedAmountOut int64  `json:"executedAmountOut"`
	EndedOrderAmount  int64  `json:"endedOrderAmount"`
	NextOrderAmount   int64  `json:"nextOrderAmount"`
	Scheduled         int64  `json:"scheduledTimestamp"`
	Executed          int64  `json:"executionTimestamp"`
	Next              int64  `json:"nextExecutionTimestamp"`
	Executor          string `json:"executor"`
	TxHash            string `json:"txHash"`
	Height            int64  `json:"height"`
	acc               *big.Int
	feeCollected      map[string]string
}

// collectRounds reads every executed round from the receipts, in commit
// order, and rejects a round executed twice.
func collectRounds(receipts []chainclient.TxResult) (map[string][]roundRecord, error) {
	rounds := map[string][]roundRecord{}
	seen := map[string]bool{}
	for _, tx := range receipts {
		if !tx.Success {
			continue
		}
		fees := tx.EventsOf("DCAExecutionFeeCollected")
		for _, event := range tx.EventsOf("DCAGroupExecuted") {
			record := roundRecord{GroupID: event["groupId"], PoolPath: event["poolPath"], Executor: event["prevAddr"], TxHash: tx.TxHash, Height: tx.Height}
			var err error
			ints := map[string]*int64{
				"executedAmountIn": &record.ExecutedAmountIn, "swapAmountOut": &record.SwapAmountOut,
				"executionFeeAmount": &record.ExecutionFee, "executedAmountOut": &record.ExecutedAmountOut,
				"endedOrderAmount": &record.EndedOrderAmount, "nextOrderAmount": &record.NextOrderAmount,
				"scheduledTimestamp": &record.Scheduled, "executionTimestamp": &record.Executed,
				"nextExecutionTimestamp": &record.Next,
			}
			for key, dest := range ints {
				if *dest, err = strconv.ParseInt(event[key], 10, 64); err != nil {
					return nil, fmt.Errorf("DCAGroupExecuted %s in tx %s: %w", key, tx.TxHash, err)
				}
			}
			if record.Round, err = strconv.ParseUint(event["round"], 10, 64); err != nil {
				return nil, fmt.Errorf("DCAGroupExecuted round in tx %s: %w", tx.TxHash, err)
			}
			var ok bool
			if record.acc, ok = new(big.Int).SetString(event["accumulatedOutputPerAmountX128"], 10); !ok {
				return nil, fmt.Errorf("DCAGroupExecuted accumulator in tx %s is not decimal", tx.TxHash)
			}
			for _, fee := range fees {
				if fee["groupId"] == record.GroupID && fee["round"] == event["round"] {
					record.feeCollected = fee
				}
			}
			key := record.GroupID + "#" + event["round"]
			if seen[key] {
				return nil, fmt.Errorf("round %d of %s was executed twice", record.Round, record.GroupID)
			}
			seen[key] = true
			rounds[record.GroupID] = append(rounds[record.GroupID], record)
		}
	}
	return rounds, nil
}

// verifyRounds checks a group's rounds against the contract's arithmetic:
// consecutive rounds, slot-aligned schedule with the minimum execution gap,
// the execution fee taken from the swap output and forwarded in full, and
// the accumulator growing by the net output per unit of input.
func verifyRounds(info chainclient.Info, spec orderSpec, rounds []roundRecord, executor string) error {
	acc := new(big.Int)
	gap := ceilDiv(spec.interval*info.MinExecutionGapRate, 10_000)
	for index, r := range rounds {
		where := fmt.Sprintf("group %s round %d", r.GroupID, r.Round)
		if r.Round != uint64(index+1) {
			return fmt.Errorf("%s: expected round %d", where, index+1)
		}
		if executor != "" && r.Executor != executor {
			return fmt.Errorf("%s: executed by %s, expected keeper %s", where, r.Executor, executor)
		}
		if r.Scheduled%spec.interval != spec.slotOffset || r.Executed < r.Scheduled {
			return fmt.Errorf("%s: scheduled %d executed %d off the %ds@%d slot", where, r.Scheduled, r.Executed, spec.interval, spec.slotOffset)
		}
		if r.PoolPath != poolPath(spec.inputToken, spec.outputToken) {
			return fmt.Errorf("%s: traded on %s", where, r.PoolPath)
		}
		fee := r.SwapAmountOut * info.ExecutionFeeRate / 10_000
		if r.ExecutionFee != fee || r.ExecutedAmountOut != r.SwapAmountOut-fee || r.SwapAmountOut <= 0 {
			return fmt.Errorf("%s: fee %d / net %d do not match swap output %d at %d bps", where, r.ExecutionFee, r.ExecutedAmountOut, r.SwapAmountOut, info.ExecutionFeeRate)
		}
		if fee > 0 && (r.feeCollected == nil || r.feeCollected["executionFeeAmount"] != strconv.FormatInt(fee, 10) ||
			r.feeCollected["forwardedAmount"] != strconv.FormatInt(fee, 10) || r.feeCollected["pendingAmount"] != "0" ||
			r.feeCollected["tokenPath"] != spec.outputToken) {
			return fmt.Errorf("%s: execution fee %d was not forwarded in full: %v", where, fee, r.feeCollected)
		}
		increment := new(big.Int).Mul(big.NewInt(r.ExecutedAmountOut), q128)
		increment.Quo(increment, big.NewInt(r.ExecutedAmountIn))
		acc.Add(acc, increment)
		if acc.Cmp(r.acc) != 0 {
			return fmt.Errorf("%s: accumulator %s, expected %s", where, r.acc, acc)
		}
		if r.NextOrderAmount != r.ExecutedAmountIn-r.EndedOrderAmount {
			return fmt.Errorf("%s: next order amount %d after selling %d with %d ending", where, r.NextOrderAmount, r.ExecutedAmountIn, r.EndedOrderAmount)
		}
		if r.NextOrderAmount > 0 {
			if expected := nextExecution(r.Scheduled, r.Executed, spec.interval, gap); r.Next != expected {
				return fmt.Errorf("%s: next execution %d, expected %d", where, r.Next, expected)
			}
		}
	}
	return nil
}

// nextExecution mirrors CalculateNextExecutionTimestampWithGap.
func nextExecution(scheduled, executed, interval, gap int64) int64 {
	after := executed
	if gap > 0 {
		after += gap - 1
	}
	slots := int64(1)
	if after >= scheduled {
		slots = (after-scheduled)/interval + 1
	}
	return scheduled + slots*interval
}

func ceilDiv(a, b int64) int64 { return (a + b - 1) / b }

func poolPath(tokenA, tokenB string) string {
	if tokenA > tokenB {
		tokenA, tokenB = tokenB, tokenA
	}
	return tokenA + ":" + tokenB + ":" + chainclient.PoolFee
}

func accAt(rounds []roundRecord, round uint64) *big.Int {
	if round == 0 {
		return new(big.Int)
	}
	if int(round) > len(rounds) {
		return nil
	}
	return rounds[round-1].acc
}

// orderOutcome is everything an order paid out.
type orderOutcome struct {
	OrderID   uint64 `json:"orderId"`
	Claimed   int64  `json:"claimed"`
	Refunded  int64  `json:"refunded"`
	Payouts   int    `json:"payouts"`
	Status    string `json:"status"`
	Completed bool   `json:"completed"`
}

// verifyOrder replays an order's claim and cancel events: every payout is
// floor(amountPerExecution * (accumulator - debt) / 2^128) for the rounds
// since the previous payout, and a cancel refunds exactly the unsold rounds.
func verifyOrder(order trackedOrder, rounds []roundRecord, receipts []chainclient.TxResult) (orderOutcome, error) {
	outcome := orderOutcome{OrderID: order.id, Status: "ACTIVE"}
	debt, ok := new(big.Int).SetString(order.debtX128, 10)
	if !ok || debt.Cmp(accAt(rounds, order.startRound)) != 0 {
		return outcome, fmt.Errorf("order %d starts with debt %s, expected the accumulator after round %d", order.id, order.debtX128, order.startRound)
	}
	id := strconv.FormatUint(order.id, 10)
	for _, tx := range receipts {
		if !tx.Success {
			continue
		}
		for _, eventType := range []string{"DCAOrderClaimed", "DCAOrderCancelled"} {
			for _, event := range tx.EventsOf(eventType) {
				if event["orderId"] != id {
					continue
				}
				if outcome.Completed {
					return outcome, fmt.Errorf("order %d paid again after it closed (tx %s)", order.id, tx.TxHash)
				}
				if event["owner"] != order.owner {
					return outcome, fmt.Errorf("order %d paid owner %s", order.id, event["owner"])
				}
				newDebt, ok := new(big.Int).SetString(event["debtX128"], 10)
				if !ok {
					return outcome, fmt.Errorf("order %d: non-decimal debt in tx %s", order.id, tx.TxHash)
				}
				settledRound := uint64(0)
				for round := order.startRound; round <= order.endRound(); round++ {
					if acc := accAt(rounds, round); acc != nil && acc.Cmp(newDebt) == 0 {
						settledRound = round
					}
				}
				if accAt(rounds, settledRound).Cmp(newDebt) != 0 {
					return outcome, fmt.Errorf("order %d settled at debt %s, which is no observed round of its range", order.id, newDebt)
				}
				owed := new(big.Int).Sub(newDebt, debt)
				owed.Mul(owed, big.NewInt(order.spec.amountPerExecution)).Quo(owed, q128)
				claimed, _ := strconv.ParseInt(event["claimedAmount"], 10, 64)
				if owed.Sign() < 0 || owed.Int64() != claimed {
					return outcome, fmt.Errorf("order %d paid %d in tx %s, expected %s", order.id, claimed, tx.TxHash, owed)
				}
				debt = newDebt
				outcome.Claimed += claimed
				outcome.Payouts++
				outcome.Status = event["status"]
				if eventType == "DCAOrderCancelled" {
					cancelRound, _ := strconv.ParseUint(event["cancelRound"], 10, 64)
					sold := max(cancelRound, order.startRound) - order.startRound
					expected := order.spec.amountPerExecution * (order.spec.executionCount - int64(sold))
					refunded, _ := strconv.ParseInt(event["refundedAmount"], 10, 64)
					if refunded != expected {
						return outcome, fmt.Errorf("order %d refunded %d at round %d, expected %d", order.id, refunded, cancelRound, expected)
					}
					outcome.Refunded = refunded
					outcome.Completed = true
				} else if event["status"] == "COMPLETED" {
					if settledRound != order.endRound() {
						return outcome, fmt.Errorf("order %d completed at round %d, expected %d", order.id, settledRound, order.endRound())
					}
					outcome.Completed = true
				}
			}
		}
	}
	return outcome, nil
}
